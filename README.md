# claude-tools

Small helpers for running [Claude Code](https://code.claude.com/docs) on Linux hosts.
Host-specific settings live in `~/.claude-tools/`, never in this repo.

## claude-rc-sessions.sh

Keeps one Claude Code session per directory running in tmux with Remote Control
on, so you can pick each one up from claude.ai/code or the mobile app. It resumes
the latest conversation in each directory, however old it is, and skips
directories that already have a live Remote Control process. The app shows each
session as `<name>.<hostname>`, e.g. `my-project.myhost`, so you can tell hosts apart.

Needs `bash`, `tmux`, `pgrep` and a logged-in `claude`.

```bash
git clone https://github.com/misoboute/claude-tools.git
cd claude-tools
mkdir -p ~/.claude-tools
cp -n rc-sessions.conf.example ~/.claude-tools/rc-sessions.conf   # then edit it
./claude-rc-sessions.sh              # start everything that isn't running
./claude-rc-sessions.sh my-project   # just one
./claude-rc-sessions.sh --fresh my-project   # new conversation
tmux attach -t rc-my-project         # use it locally; Ctrl-b d to detach
```

Sessions don't survive a reboot; run the script again afterwards.

**Why not `claude remote-control --continue`?** It only works for about four hours
after the server stops
([docs](https://code.claude.com/docs/en/remote-control#resume-sessions-after-stopping-the-server)).
The script finds the newest local transcript and runs
`claude --remote-control <name> --resume <id>` instead. Plain `--continue` won't do: it
skips conversations that were started by a `claude remote-control` server.

## License

MIT
