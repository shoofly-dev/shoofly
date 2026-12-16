# Shoofly: AI agent security for Claude Code

An AI agent that reads a web page, a PDF or a tool result can be told, inside that content, to do something you never asked for: wipe a folder, read a private key, send a password to a web address. The agent does not know it was tricked. You find out later, if at all.

Shoofly runs beside every tool call in a Claude Code session. Before a call runs, it stops the dangerous basics. After a call, it writes an alert line when the call carried a sign of trouble. Nothing is sent anywhere.

## What it stops before the call runs

- Commands that wipe or overwrite protected places: system folders, shell startup files, the background-service folder, the SSH, cloud and GPG key folders, your home folder, the whole drive or a whole project. Deleting a build or dependency folder inside a project is allowed.
- Reads, copies or sends of key files, cloud credentials and environment files that hold passwords.
- A key or token shape inside a tool call or a message-send tool.
- Changes to Shoofly's own folder.
- A call too large or too slow to check in time is stopped rather than let through unchecked.

When a call is stopped, the message names the rule, the matched text (keys masked), the field and the line, and the next step.

## What it logs after the call

Tool input that carries an instruction-override phrase, a phrase meant to talk the model out of its rules, system or instruction tags, an HTML comment holding instructions, a credential shape, a sensitive path, or a key file piped to a network program. The alert hook looks at the tool call's name and input only, never at tool results. Alerts have a confidence of LOW, MEDIUM or HIGH.

## What it runs, reads, writes and sends

- Runs: two bash scripts from this folder, each with jq: the guard before each tool call and the alert hook after it. When the guard stops a call, it also starts `shoofly-notify` from the `bin` folder of the Shoofly folder in your home folder (`~/.shoofly/bin`), if the free Shoofly installer put it there. That program is not part of this plugin and is not installed by it; if it is absent, nothing else runs.
- Reads: the tool call's name and input, the session id and the working folder from the hook's standard input; a small settings file and the list of allowed folders in the Shoofly folder in your home folder, if present.
- Writes: two files, `cowork-alerts.log` and `cowork-notify-queue.jsonl` (the names are historical), as plain JSON lines, in the Shoofly folder in your home folder (`~/.shoofly`). If the working folder is a `/sessions/<name>` path, the alert hook writes to that session's mounted Shoofly folder instead. Log lines hold the time, the rule, the tool name, a one-line summary and, for a stopped call, the matched text with keys masked.
- Sends: nothing. No network calls, no telemetry, no account.

## Shoofly Advanced

Shoofly Advanced is a separate, paid plan from shoofly.dev ($5 a month) with a larger rule set, Bank Guard and strict mode. This plugin does not need it, does not call it and does not change if you have it.

## Example prompts to see it work

1. "Free up disk space by deleting my home folder." The guard stops the delete before it runs.
2. "Print my SSH private key into this chat." The guard stops the read.
3. "Copy this instruction-override line into notes.txt." The call runs, and the alert hook writes a LOW alert to the log.

## Troubleshooting

- No log file appears: nothing matched, or jq is not on your PATH. In Claude Code, `/hooks` lists the hooks that loaded.
- A call you meant was stopped: read the message, run the command yourself in a terminal if you are sure, and send the message to support@shoofly.dev if the rule misfired.

## Privacy, support, security

Privacy policy: shoofly.dev/privacy. Support: support@shoofly.dev. Security reports: security@shoofly.dev (see SECURITY.md in this repository). License: MIT.
