## Summary

<!-- Briefly describe what this PR changes and why -->

## Verification Checklist

- [ ] `bash -n` and `shellcheck` pass on all scripts under `scripts/` and `hooks/`
- [ ] `docker compose config -q` passes without errors
- [ ] Container build and smoke test succeed on target architecture(s)
- [ ] No real tokens, `.pem` keys, `.env` values, or personal host/repository names are included
