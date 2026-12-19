# Security Policy

## Scope & Threat Model

**Lucky Skydive** is a macOS computer-use desktop agent with Accessibility (`CGEvent` / `AXUIElement`), Screen Recording (`ScreenCaptureKit`), and Microphone (`AVAudioEngine`) privileges. Because desktop automation carries inherent security risks, Skydive enforces defense-in-depth by default:

1. **Physical Takeover & Instant Kill-Switch**:
   - Double-press `Escape` anywhere to immediately cancel active tasks and release all held keys/mouse buttons.
   - Moving the physical mouse or typing on the physical keyboard revokes agent control immediately.
2. **Two-Layer Safety Guardian (`SafetyGuardian` + `GuardianDecisionClient`)**:
   - **Layer 1 (0 ms Deterministic)**: detects macOS Secure Input (password/keychain fields), destructive shell commands (`rm -rf`, `sudo`, `git push --force`, etc.), risky click targets, and sensitive credential/settings apps (gated under `.strict` mode for `focus_app`).
   - **Layer 2 (Semantic AI Decision Model)**: audits mutating actions in external/sensitive contexts (`Smart Risk` default with fail-closed behavior on unknown focus) before execution, presenting a `GuardianCard` approval prompt when risk is detected.
3. **Untrusted Data Framing**:
   - External desktop signals (such as running macOS application names) are sanitized and wrapped in explicit untrusted-data tags (`<running_apps_untrusted_data>`) before entering prompts.
4. **Local Credential Storage**:
   - API keys are stored locally in owner-only `0600` `~/Library/Application Support/Skydive/credentials.json` (with environment variable fallback) and redacted automatically in diagnostics exports (`SecretRedactor`).
   - Never commit API keys, personal loopback routes, or signing certificates to Git.
5. **Zero-Surprise Cloud Cost Protection**:
   - Default OpenRouter presets are strictly `:free`-only, and automatic failover never promotes a `:free` model to a paid slug.

## Reporting a Vulnerability

If you discover a security issue (e.g., a `SafetyGuardian` bypass, prompt-injection escalation, credential leak, or unsafe `CGEvent` handling):

- **Do not open a public issue with exploit details.**
- Report privately via **GitHub Security Advisories** (`Security → Advisories → Report a vulnerability`) on `Luckycat133/lucky-skydive`.
- Include reproduction steps, macOS version, affected target/file, and potential impact. We aim to acknowledge reports within 72 hours.
