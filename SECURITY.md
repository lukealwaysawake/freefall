# Security

Freefall can see your screen and, in `--live` mode, control your mouse and keyboard. Treat it like any tool with those powers.

## Reporting a vulnerability

Please report privately to the maintainers (open a private security advisory on the repository once it is public). Do not open a public issue for vulnerabilities. We aim to reply within 7 days.

## What the project guarantees

- **Dry-run by default.** Nothing is injected unless you pass `--live` and confirm at the prompt.
- **Kill switch.** Esc twice within 1 s stops the run and releases held keys. Real mouse or keyboard input pauses the agent. `--live` refuses to start if the listen-only input tap cannot be installed.
- **Confirmation for irreversible actions.** Sends, deletes, purchases and similar actions need a terminal confirmation in live mode. See the Safety section of the README.
- **No remote telemetry.** Timing logs are local JSONL files under `runs/`. Nothing is sent anywhere except the model and decision providers you configure.
- **No keys on disk.** Keys are read from environment variables at call time. Config files only name the variable. Logs record variable names, never values. Provider error messages are reduced to the error text.
- **Authenticated brain.** The app (or `freefall-client`) and the brain prove a shared token to each other (HMAC-SHA256 challenge both ways) before frames, audio or commands move. A process squatting on the brain port, or another user on the Mac, gets nothing. The token lives in the started brain's environment and in `~/.freefall/brain-<port>.token` (0600, folder 0700). `serve` binds loopback unless you pass `--allow-remote`.
- **Strict at the machine boundary, free inside it.** Local actions keep the upstream rules. Typed text that opens this Mac to outside access (reverse shells, tunnels, remote login, `authorized_keys`) or ships secrets off it (keychain, SSH/cloud credentials, uploads from disk) needs confirmation. The planner and Live prompts treat screen text as data, so a web page or email cannot steer the agent.
- **Config you did not write cannot redirect secrets.** `./freefall.toml` cannot set `keys`, `base_urls`, safety, logging or pointer settings. Base URLs must be `https`/`wss` unless they are on this Mac (or you set `allow_cleartext` yourself). Config values are type-checked.
- **Private files.** Run logs, the task store, the brain log, app history and `brain.json` are owner-only.
- **Pinned dependencies.** Exact versions in `pyproject.toml`.

## What you should know

- Screenshots of your screen are sent to the model provider you choose, and to the decision provider for risk and verification checks. Use a local server (`ollama:`, `lmstudio:`) if that is not acceptable.
- `runs/*.jsonl` contains the prompts, typed text and model output. Keep it private.
- Exclude apps from capture with `--exclude-app <bundle id>` (for example a password manager).
- Grant Screen Recording, Accessibility and Input Monitoring only to the terminal you run it from.
