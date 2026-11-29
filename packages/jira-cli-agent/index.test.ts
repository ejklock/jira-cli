import assert from "node:assert/strict"
import { mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { test } from "node:test"
import { fileURLToPath } from "node:url"
import * as mod from "./index.ts"

const { server } = mod
const plugin = mod.default as any

const skillsDir = fileURLToPath(new URL("./skills", import.meta.url))

const run = async (config: Record<string, any>) => {
  const hooks = await server()
  await hooks.config(config)
  return config
}

test("an empty config gets the default jira-cli server and the skills directory", async () => {
  const config = await run({})
  assert.deepEqual(config.mcp["jira-cli"], { type: "local", command: ["jira", "mcp"] })
  assert.deepEqual(config.skills.paths, [skillsDir])
})

test("a user jira-cli entry is left unchanged", async () => {
  const user = { type: "local", command: ["/opt/jira", "mcp"], environment: { A: "1" }, timeout: 20000, enabled: false }
  const config = await run({ mcp: { "jira-cli": structuredClone(user) } })
  assert.deepEqual(config.mcp["jira-cli"], user)
})

test("another user MCP entry is left unchanged", async () => {
  const other = { type: "local", command: ["x"] }
  const config = await run({ mcp: { other: structuredClone(other) } })
  assert.deepEqual(config.mcp.other, other)
  assert.deepEqual(config.mcp["jira-cli"], { type: "local", command: ["jira", "mcp"] })
})

test("existing skills paths and keys are kept and the directory is appended", async () => {
  const config = await run({ skills: { paths: ["/a"], urls: ["u"] } })
  assert.deepEqual(config.skills, { paths: ["/a", skillsDir], urls: ["u"] })
})

test("running the hook twice lists the skills directory once", async () => {
  const config = await run({})
  await run(config)
  assert.deepEqual(config.skills.paths, [skillsDir])
})

const tick = () => new Promise((resolve) => setTimeout(resolve, 5))

const fakeEditor = (initial: Record<string, unknown> = {}) => {
  const entries = new Map(Object.entries(initial))
  return {
    entries,
    get: (name: string) => entries.get(name),
    set: (name: string, config: unknown) => void entries.set(name, config),
  }
}

type Skill = { id: string; name: string; description: string; path: string; content: string }

const fakeSkills = (initial: Skill[] = []) => {
  const skills = [...initial]
  return {
    skills,
    list: () => skills,
    get: (id: string) => skills.find((skill) => skill.id === id),
    add: (skill: Skill) => void skills.push(skill),
    update: () => {},
    remove: () => {},
  }
}

const skillFile = fileURLToPath(new URL("./skills/jira-ticket/SKILL.md", import.meta.url))

const runSetup = async (editor = fakeEditor(), skills = fakeSkills(), file?: string) => {
  await plugin.setup(
    {
      mcp: { transform: async (edit: (e: typeof editor) => void) => { await tick(); edit(editor) } },
      skill: { transform: async (edit: (e: typeof skills) => void) => { await tick(); edit(skills) } },
    },
    file,
  )
  return { editor, skills }
}

const withSkillFile = async (text: string, body: (file: string) => Promise<void>) => {
  const dir = mkdtempSync(join(tmpdir(), "jira-cli-agent-"))
  try {
    const file = join(dir, "SKILL.md")
    writeFileSync(file, text)
    await body(file)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
}

test("the default export is a definition with the jira-cli id and a setup function", () => {
  assert.equal(plugin.id, "jira-cli")
  assert.equal(typeof plugin.setup, "function")
})

test("the default export carries the 1.x server factory that OpenCode 1.x reads from it", () => {
  assert.equal(plugin.server, server)
})

test("setup registers the default jira-cli server on an empty editor", async () => {
  const { editor } = await runSetup()
  assert.deepEqual(editor.entries.get("jira-cli"), { type: "local", command: ["jira", "mcp"] })
})

test("setup leaves a user jira-cli entry unchanged", async () => {
  const user = { type: "local", command: ["/opt/jira", "mcp"], environment: { A: "1" }, timeout: 20000, enabled: false }
  const { editor } = await runSetup(fakeEditor({ "jira-cli": structuredClone(user) }))
  assert.deepEqual(editor.entries.get("jira-cli"), user)
})

test("setup keeps another user server and adds jira-cli", async () => {
  const other = { type: "local", command: ["x"] }
  const { editor } = await runSetup(fakeEditor({ other: structuredClone(other) }))
  assert.deepEqual(editor.entries.get("other"), other)
  assert.deepEqual(editor.entries.get("jira-cli"), { type: "local", command: ["jira", "mcp"] })
})

test("setup resolves only after the delayed server and skill transforms have taken effect", async () => {
  const { editor, skills } = await runSetup()
  assert.equal(editor.entries.has("jira-cli"), true)
  assert.equal(skills.skills.length, 1)
})

test("setup registers the jira-ticket skill from SKILL.md on an empty editor", async () => {
  const { skills } = await runSetup()
  assert.equal(skills.skills.length, 1)
  const [skill] = skills.skills
  assert.equal(skill?.id, "jira-ticket")
  assert.equal(skill?.name, "jira-ticket")
  assert.match(skill?.description ?? "", /^Read Jira Cloud issue data/)
  assert.equal(skill?.path, skillFile)
  assert.match(skill?.content ?? "", /^\n?# jira-ticket/)
  assert.doesNotMatch(skill?.content ?? "", /^---/)
})

test("setup leaves an existing jira-ticket skill unchanged", async () => {
  const mine: Skill = { id: "jira-ticket", name: "mine", description: "d", path: "/x/SKILL.md", content: "c" }
  const { skills } = await runSetup(fakeEditor(), fakeSkills([mine]))
  assert.deepEqual(skills.skills, [mine])
})

test("setup keeps another skill and adds jira-ticket", async () => {
  const other: Skill = { id: "other", name: "other", description: "d", path: "/o/SKILL.md", content: "c" }
  const { skills } = await runSetup(fakeEditor(), fakeSkills([other]))
  assert.deepEqual(skills.skills.map((skill) => skill.id), ["other", "jira-ticket"])
})

test("setup run twice on the same editor and skills leaves one server and one skill", async () => {
  const { editor, skills } = await runSetup()
  await runSetup(editor, skills)
  assert.equal(editor.entries.size, 1)
  assert.equal(skills.skills.length, 1)
})

test("setup takes the name and description from the frontmatter and the rest as content", async () => {
  await withSkillFile("---\nname: demo\ndescription: Does a demo\n---\n\n# Demo\nbody\n", async (file) => {
    const { skills } = await runSetup(fakeEditor(), fakeSkills(), file)
    assert.deepEqual(skills.skills, [
      { id: "demo", name: "demo", description: "Does a demo", path: file, content: "\n# Demo\nbody\n" },
    ])
  })
})

test("setup throws naming the missing key when the frontmatter lacks a description", async () => {
  await withSkillFile("---\nname: demo\n---\nbody\n", async (file) => {
    await assert.rejects(runSetup(fakeEditor(), fakeSkills(), file), /description/)
  })
})

test("setup throws naming the missing key when the frontmatter lacks a name", async () => {
  await withSkillFile("---\ndescription: x\n---\nbody\n", async (file) => {
    await assert.rejects(runSetup(fakeEditor(), fakeSkills(), file), /name/)
  })
})

test("setup throws when the file has no frontmatter", async () => {
  await withSkillFile("# no frontmatter\n", async (file) => {
    await assert.rejects(runSetup(fakeEditor(), fakeSkills(), file), /frontmatter/)
  })
})
