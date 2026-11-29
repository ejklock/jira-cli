import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"

type McpEntry = { type: "local"; command: string[] } & Record<string, unknown>
type OpencodeConfig = {
  mcp?: Record<string, McpEntry>
  skills?: { paths?: string[] }
}

const skillsDir = fileURLToPath(new URL("./skills", import.meta.url))

type Skill = { id: string; name: string; description: string; path: string; content: string }
type PluginContext = {
  mcp: { transform(edit: (editor: { get(name: string): unknown; set(name: string, config: McpEntry): void }) => void): Promise<unknown> }
  skill: { transform(edit: (editor: { get(id: string): unknown; add(skill: Skill): void }) => void): Promise<unknown> }
}

const skillFile = fileURLToPath(new URL("./skills/jira-ticket/SKILL.md", import.meta.url))

const readSkill = (path: string): Skill => {
  const match = /^---\r?\n([\s\S]*?)\r?\n---\r?\n?([\s\S]*)$/.exec(readFileSync(path, "utf8"))
  if (match === null) throw new Error(`${path} has no frontmatter between leading --- lines`)
  const key = (name: string): string => {
    const value = new RegExp(`^${name}:[ \\t]*(.+?)[ \\t]*$`, "m").exec(match[1] ?? "")?.[1]
    if (value === undefined) throw new Error(`${path} frontmatter has no ${name}`)
    return value
  }
  return { id: key("name"), name: key("name"), description: key("description"), path, content: match[2] ?? "" }
}

// OpenCode 1.19 can register an MCP server and a skills directory only by
// mutating the merged config in the `config` hook. A user's own
// `jira-cli` entry wins over the default, and the skills directory is
// listed once however often the hook runs.
export const server = async () => ({
  config: async (config: OpencodeConfig): Promise<void> => {
    config.mcp = { "jira-cli": { type: "local", command: ["jira", "mcp"] }, ...config.mcp }
    const paths = config.skills?.paths ?? []
    config.skills = { ...config.skills, paths: paths.includes(skillsDir) ? paths : [...paths, skillsDir] }
  },
})

// OpenCode 2.x loads a default definition and registers through the
// `mcp` and `skill` transforms, each awaited so the registration is in
// place when setup resolves. Its skill editor takes whole skills, not a
// directory, and the content is the SKILL.md body without the frontmatter.
// The file is read before the transform so a malformed SKILL.md fails setup
// instead of disabling the plugin's skill state. The v1 `server` factory
// rides on the same object because 1.x keeps reading it.
export default {
  id: "jira-cli",
  server,
  async setup(ctx: PluginContext, file: string = skillFile): Promise<void> {
    const skill = readSkill(file)
    await ctx.mcp.transform((editor) => {
      if (editor.get("jira-cli") === undefined) editor.set("jira-cli", { type: "local", command: ["jira", "mcp"] })
    })
    await ctx.skill.transform((editor) => {
      if (editor.get(skill.id) === undefined) editor.add(skill)
    })
  },
}
