# Security

tellyou sees the screen, hears the microphone and can press keys and run commands, so a hole in it matters. Reports are welcome.

## Reporting

Please do not open a public issue for a vulnerability. Use **Security, Report a vulnerability** on the repository page, or write to the author through [gromov.live](https://gromov.live). Say what you did, what happened and which version it was.

## What the app does to keep things yours

- **Keys** live in `~/.config/tellyou/config.json`, readable by you alone. They are sent only to the service they belong to and are never written to the log.
- **The terminal tool** never reads `~/.config/tellyou`, SSH keys, the keychain, `.env` files or browser stores. Commands that only look run at once; anything in hidden folders or `~/Library`, any file named like a key or a password, and every command that changes something waits for your yes.
- **Web pages** opened for a model other than Claude: public addresses only, checked again on every redirect, and an address the model made up itself is shown to you first.
- **Connected apps and MCP servers**: sending, creating, changing and deleting wait for your yes.
- **Updates** are taken only when signed with the project's release key, whose private half is not on GitHub.
- **The log and the memory file** are readable by you alone.

## What it cannot protect

- What is on your screen goes to the model you chose as a screenshot. A key that is visible on the screen while you ask is in that picture.
- Text on a web page or in a document can try to give the model instructions. The gates above limit what such text can make it do; they do not make the model immune to it.
- The builds are not notarised by Apple yet.
