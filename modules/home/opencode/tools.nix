# Named action sets for agent allow-lists: tool names or `<server>_<tool>`;
# wildcards allowed, a `!` prefix denies.
{
  read = [
    "read"
    "glob"
    "grep"
  ];

  # Edit also covers the write and patch tools.
  write = [
    "edit"
    "shell"
  ];

  # Web search (ai-search provider).
  research = [ "websearch" ];

  # Code Mode session utilities (rename/move sessions, list models, MCP resources).
  opencode = [ "opencode_*" ];

  github = [ "mcp_github_*" ];
  # GitHub without writes: fetching, listing, and searching only.
  githubRead = [
    "mcp_github_get_*"
    "mcp_github_list_*"
    "mcp_github_search_*"
  ];
  context7 = [ "mcp_context7_*" ];
  jira = [ "mcp_jira_jira_*" ];
  confluence = [ "mcp_jira_confluence_*" ];
  ghidra = [ "mcp_ghidra_*" ];
  playwright = [ "mcp_playwright_*" ];

  # Typing, screenshots, tab handling and the autonomous agent are unreliable
  # in browser-use; playwright covers them.
  browseruse = [
    "mcp_browseruse_*"
    "!mcp_browseruse_browser_type"
    "!mcp_browseruse_browser_screenshot"
    "!mcp_browseruse_browser_list_tabs"
    "!mcp_browseruse_browser_switch_tab"
    "!mcp_browseruse_browser_close_tab"
    "!mcp_browseruse_browser_retry_with_browser_use_agent"
  ];
}
