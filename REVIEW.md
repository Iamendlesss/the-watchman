# Review rules

- A failure here can mean real money lost once live mode exists, a private key or API key exposed, or the owner's wallet address published. Anything that could lead there is Important.
- Changes near these are Important: the live-mode refusal in `parseConfig()`, the swap program allowlist, any path that could move funds, and opening positions anywhere other than `tryOpen` in `src/engine.ts`.
- Every claim about behavior needs a file and line.
- If a bug is part of a pattern, say so and list every place it occurs.
- When `src/risk.ts` or `src/strategy/exits.ts` changes, check the tests cover the changed limits. When the scanner or stream code changes, check reconnects and the Helius daily cap.
- Skip lockfiles, generated files and anything the Security gate already checks (npm audit, Gitleaks, Semgrep, typecheck, tests).
- Style and naming are Nit. Report at most five.
