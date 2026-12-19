# Shoofly

Drop-in runtime security for OpenClaw and Claude Code agents.

```
curl -fsSL https://shoofly.dev/install.sh | bash
```

Shoofly Basic is free and open source. In Claude Code it blocks commands that wipe your home folder, your whole drive or a whole project, blocks reads or sends of your keys and login files (.env files, private keys, cloud logins), and alerts you on your computer. On OpenClaw it alerts you. Shoofly Advanced blocks before the call runs and adds the rules for "ignore your instructions" tricks and hidden-instruction patterns, Bank Guard, alerts on your phone, rule updates, strict mode and priority support.

## How it works

1. Run `curl -fsSL https://shoofly.dev/install.sh | bash` in your agent project
2. **Basic:** In Claude Code, a hook runs before each tool call and blocks commands that wipe your home folder, your whole drive or a whole project, and reads or sends of your keys and login files (.env files, private keys, cloud logins); it alerts you on your computer. On OpenClaw, a watcher reads your agent's log and alerts you. The Basic files are in this repository. The Claude Code plugin is the `plugins/shoofly-basic` folder of this repository.
3. **Advanced:** The paid installer adds the blocker, which checks every tool call before it runs in Claude Code and OpenClaw, plus Bank Guard and the rest of the Advanced rule set. One install code works on up to 3 of your machines while your subscription is active.

## Tiers

- 🪰🧹 **Shoofly Basic**: Shoofly Basic is free and open source. In Claude Code it blocks commands that wipe your home folder, your whole drive or a whole project, blocks reads or sends of your keys and login files (.env files, private keys, cloud logins), and alerts you on your computer. On OpenClaw it alerts you. Install: `curl -fsSL https://shoofly.dev/install.sh | bash`
- ⚡🪰⚡ **Shoofly Advanced**: Shoofly Advanced blocks before the call runs and adds the rules for "ignore your instructions" tricks and hidden-instruction patterns, Bank Guard, alerts on your phone, rule updates, strict mode and priority support. Shoofly Advanced is $5 a month. Cancel anytime. Get it: https://shoofly.dev/advanced

## Open source

Shoofly Basic is open source under the MIT License. Shoofly Advanced is proprietary. The Basic files and the Basic rules in this repository are MIT. Shoofly Advanced comes from the paid installer at shoofly.dev.

→ [shoofly.dev](https://shoofly.dev)
