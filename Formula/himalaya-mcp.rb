# typed: false
# frozen_string_literal: true

# HimalayaMcp formula for the data-wise/tap Homebrew tap.
class HimalayaMcp < Formula
  desc "Privacy-first email MCP server and Claude Code plugin wrapping himalaya CLI"
  homepage "https://github.com/Data-Wise/himalaya-mcp"
  url "https://github.com/Data-Wise/himalaya-mcp/archive/refs/tags/v2.3.1.tar.gz"
  sha256 "d46df8d8748af74b33c46a31ab30d5ad5898d79f56698604297420ff519c0f11"
  license "MIT"
  revision 4

  depends_on "himalaya"
  depends_on "jq"
  depends_on "node"

  def install
    bin.mkpath

    system "npm", "install", *std_npm_args(prefix: false)
    system "npm", "run", "build"
    system "npm", "run", "build:bundle"

    mkdir_p libexec/".claude-plugin"
    cp "himalaya-mcp-plugin/.claude-plugin/plugin.json", libexec/".claude-plugin/plugin.json"
    cp ".claude-plugin/marketplace.json", libexec/".claude-plugin/marketplace.json"
    libexec.install ".mcp.json" if (buildpath/".mcp.json").exist?
    libexec.install "dist" if (buildpath/"dist").exist?
    libexec.install "man" if (buildpath/"man").exist?
    cp_r "himalaya-mcp-plugin/skills", libexec/"skills"
    cp_r "himalaya-mcp-plugin/agents", libexec/"agents"
    cp_r "himalaya-mcp-plugin/.claude-plugin/hooks", libexec/".claude-plugin/hooks" if (buildpath/"himalaya-mcp-plugin/.claude-plugin/hooks").exist?
    cp_r "himalaya-mcp-plugin/hooks", libexec/"hooks" if (buildpath/"himalaya-mcp-plugin/hooks").exist?

    # Install groff man pages to share/man/manN/
    man1.install Dir.glob("#{libexec}/man/man1/*") if (libexec/"man/man1").exist?

    (bin/"himalaya-mcp").write <<~EOS
      #!/bin/bash
      exec node "#{libexec}/dist/cli/index.js" "$@"
    EOS
    chmod "+x", bin/"himalaya-mcp"

    (bin/"himalaya-mcp-install").write <<~EOS
      #!/bin/bash
      # NOTE: Not using set -e to handle permission errors gracefully

      PLUGIN_NAME="himalaya-mcp"
      # Claude Code plugin id and the marketplace it is installed from (manifest
      # `claude_plugin`; `<name>@local-plugins` when the plugin is in no marketplace).
      PLUGIN_REF="himalaya@data-wise"
      MARKETPLACE="data-wise"
      TARGET_DIR="$HOME/.claude/plugins/$PLUGIN_NAME"
      # Copy from the stable opt path — Homebrew repoints opt/<name> across upgrades.
      # Run by the user (Homebrew's sandboxed post_install cannot reach ~/.claude).
      SOURCE_DIR="$(brew --prefix)/opt/himalaya-mcp/libexec"

      # Strip unrecognized keys from plugin.json (Claude Code rejects them)
      PLUGIN_JSON="$SOURCE_DIR/.claude-plugin/plugin.json"
      if grep -q 'claude_md_budget' "$PLUGIN_JSON" 2>/dev/null; then
          python3 -c "import json,sys;p=sys.argv[1];d=json.load(open(p));c={k:v for k,v in d.items() if k in('name','version','description','author','skills','hooks')};f=open(p,'w');json.dump(c,f,indent=2);f.write(chr(10));f.close()" "$PLUGIN_JSON" 2>/dev/null || true
      fi

      echo "Installing Himalaya MCP plugin to Claude Code..."

      # Create plugins directory if it doesn't exist
      mkdir -p "$HOME/.claude/plugins" 2>/dev/null || true

      # Remove any existing installation. NOTE: older versions installed a SYMLINK
      # here — we now install a REAL copy, so this also MIGRATES legacy symlink
      # installs to a real directory.
      if [ -L "$TARGET_DIR" ] || [ -d "$TARGET_DIR" ]; then
          rm -rf "$TARGET_DIR" 2>/dev/null || rm -f "$TARGET_DIR" 2>/dev/null || true
      fi

      # Install a REAL copy of the Homebrew-managed files (never a symlink).
      # Use a tar pipe rather than `cp -R`: tar copies symlinks AS symlinks, so the
      # intentionally-broken governance test fixtures don't abort the copy on macOS
      # BSD cp. LINK_SUCCESS gates the success/fallback branches below.
      LINK_SUCCESS=false
      if [ -d "$SOURCE_DIR" ] && mkdir -p "$TARGET_DIR" 2>/dev/null; then
          if ( cd "$SOURCE_DIR" && tar cf - . ) 2>/dev/null | ( cd "$TARGET_DIR" && tar xf - ) 2>/dev/null; then
              # Verify the copy actually landed before declaring success
              if [ -f "$TARGET_DIR/.claude-plugin/plugin.json" ]; then
                  LINK_SUCCESS=true
              fi
          fi
          [ "$LINK_SUCCESS" = true ] || rm -rf "$TARGET_DIR" 2>/dev/null || true
      fi

      if [ "$LINK_SUCCESS" = true ]; then

          # Try to auto-enable via jq if available
          # Skip if Claude Code is running (holds file locks that can block mv)
          SETTINGS_FILE="$HOME/.claude/settings.json"
          AUTO_ENABLED=false
          CLAUDE_RUNNING=false

          if pgrep -x "claude" >/dev/null 2>&1; then
              CLAUDE_RUNNING=true
          fi

          if [ "$CLAUDE_RUNNING" = false ] && command -v jq &>/dev/null && [ -f "$SETTINGS_FILE" ]; then
              TEMP_FILE=$(mktemp)
              if jq --arg plugin "$PLUGIN_REF" '.enabledPlugins[$plugin] = true' "$SETTINGS_FILE" > "$TEMP_FILE" 2>/dev/null; then
                  mv "$TEMP_FILE" "$SETTINGS_FILE" 2>/dev/null && AUTO_ENABLED=true
              fi
              [ -f "$TEMP_FILE" ] && rm -f "$TEMP_FILE" 2>/dev/null
          fi

          echo "✅ Himalaya MCP plugin files copied to $TARGET_DIR"

          # Register with Claude Code through the marketplace it actually loads the
          # plugin from. CLI registration is safe while Claude Code is running (the
          # CLAUDE_RUNNING guard above only protects the direct settings.json edit).
          REGISTERED=false
          if command -v claude &>/dev/null; then

              claude plugin marketplace update "$MARKETPLACE" >/dev/null 2>&1 || true
              if claude plugin list 2>/dev/null | grep -qF "$PLUGIN_REF"; then
                  claude plugin update "$PLUGIN_REF" >/dev/null 2>&1 && REGISTERED=true
              else
                  claude plugin install "$PLUGIN_REF" >/dev/null 2>&1 && REGISTERED=true
              fi
          fi

          echo ""
          if [ "$REGISTERED" = true ]; then
              echo "Registered $PLUGIN_REF with Claude Code. Restart Claude Code to load it."
          else
              echo "Could not register $PLUGIN_REF automatically. Run:"
              echo "  claude plugin marketplace update $MARKETPLACE"
              echo "  claude plugin install $PLUGIN_REF"
          fi

          echo ""
          echo "15 email skills available:"
          echo "  /email:inbox       - List and browse inbox"
          echo "  /email:triage      - Classify emails (actionable/FYI/skip)"
          echo "  /email:digest      - Daily email digest"
          echo "  /email:reply       - Draft and send replies"
          echo "  /email:compose     - Compose new emails"
          echo "  /email:forward     - Forward email with context"
          echo "  /email:attachments - Manage attachments"
          echo "  /email:export      - Export to markdown + clipboard"
          echo "  /email:threads     - View conversation threads"
          echo "  /email:search      - Search emails by keyword, sender, flags"
          echo "  /email:manage      - Bulk email operations"
          echo "  /email:stats       - Inbox statistics"
          echo "  /email:config      - Setup wizard"
          echo "  /email:morning     - Morning email briefing"
          echo "  /email:help        - Help hub for all commands"
      else
          echo "⚠️  Automatic install failed (could not copy plugin files)."
          echo ""
          echo "Copy the plugin into place manually to complete installation:"
          echo ""
          echo "  mkdir -p $TARGET_DIR && ( cd $SOURCE_DIR && tar cf - . ) | ( cd $TARGET_DIR && tar xf - )"
          echo ""
          exit 0  # Don't fail the brew install
      fi

    EOS

    (bin/"himalaya-mcp-uninstall").write <<~EOS
      #!/bin/bash
      set -e

      PLUGIN_NAME="himalaya-mcp"
      TARGET_DIR="$HOME/.claude/plugins/$PLUGIN_NAME"

      if [ -L "$TARGET_DIR" ] || [ -d "$TARGET_DIR" ]; then
          rm -rf "$TARGET_DIR"
          echo "✅ Himalaya MCP plugin uninstalled"
      else
          echo "Plugin not found at $TARGET_DIR"
      fi

    EOS

    chmod "+x", bin/"himalaya-mcp-install"
    chmod "+x", bin/"himalaya-mcp-uninstall"
  end

  def post_install
    # Strip keys not recognized by Claude Code's strict plugin.json schema
    # atomic_write: Homebrew's Pathname#write refuses to overwrite a file
    require "json"
    plugin_json = libexec/".claude-plugin/plugin.json"
    return unless plugin_json.exist?

    allowed_keys = %w[name version description author skills hooks]
    data = JSON.parse(plugin_json.read)
    cleaned = data.slice(*allowed_keys)
    plugin_json.atomic_write("#{JSON.pretty_generate(cleaned)}\n") if cleaned.size < data.size
  rescue
    nil
  end

  def post_uninstall
    system bin/"himalaya-mcp-uninstall" if (bin/"himalaya-mcp-uninstall").exist?
  end

  def caveats
    <<~EOS
      15 email skills for Claude Code:
        /email:inbox   /email:triage   /email:digest
        /email:reply   /email:compose  /email:forward
        /email:attachments  /email:export  /email:threads
        /email:search  /email:manage   /email:stats
        /email:config  /email:morning  /email:help

      22 MCP tools available (incl. health_check for IMAP diagnostics).

      For Claude Desktop: himalaya-mcp setup

      Requires himalaya CLI with at least one configured account.
      See: https://github.com/Data-Wise/himalaya-mcp

      Claude Code setup (Homebrew's sandbox can't write to ~/.claude, so run these yourself):
        claude plugin marketplace update data-wise
        claude plugin install himalaya@data-wise   # first install
        claude plugin update himalaya@data-wise    # after upgrades
      Then restart Claude Code.

      Man pages installed to share/man/man1/:
        man himalaya-mcp
        man himalaya-mcp-doctor

      For more information:
        https://github.com/Data-Wise/himalaya-mcp
    EOS
  end

  test do
    assert_path_exists libexec/".claude-plugin/plugin.json"
    hook_path = ".claude-plugin/hooks/session-start.sh"
    hook_path = "hooks/session-start.sh" unless (libexec/".claude-plugin/hooks/session-start.sh").exist?
    assert_path_exists libexec/hook_path
    hook_path = ".claude-plugin/hooks/pre-send.sh"
    hook_path = "hooks/pre-send.sh" unless (libexec/".claude-plugin/hooks/pre-send.sh").exist?
    assert_path_exists libexec/hook_path
    assert_path_exists bin/"himalaya-mcp"
    assert_path_exists libexec/"dist/index.js"
    assert_predicate libexec/"skills", :directory?
    assert_predicate libexec/"agents", :directory?
    assert_predicate man1/"himalaya-mcp.1", :file?
    assert_predicate man1/"himalaya-mcp-doctor.1", :file?
    assert_predicate man1/"himalaya-mcp-setup.1", :file?
    assert_predicate man1/"himalaya-mcp-install-ext.1", :file?
    assert_predicate man1/"himalaya-mcp-remove-ext.1", :file?
  end
end
