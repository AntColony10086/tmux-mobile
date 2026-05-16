# Mac side: nothing to install

Live tmux mobile no longer requires anything on the Mac. The iPad
app talks directly to your Mac's tmux over SSH.

Prerequisites (you almost certainly already have these):

- **tmux installed.** Any version. `brew install tmux` if needed.
- **SSH enabled.** *System Settings → General → Sharing → Remote
  Login → on.*

That's it. The iPad app handles PATH internally by prefixing each
command with `PATH=/opt/homebrew/bin:/usr/local/bin:$PATH`, so it
finds tmux regardless of your shell config.

## Cleaning up an old install

If you previously installed the Python scanner daemon (`install.sh`
in an older version), run:

```bash
./uninstall.sh --purge
```

This unloads the launchd job, removes its plist + data dir + the
`~/.tmux-mobile` CLI directory, and strips the PATH patch that was
appended to `~/.zshenv`. After that, nothing about tmux-mobile
remains on the Mac side.
