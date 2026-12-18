# Confirm a recipient change during backfill

Ordinary webhook retries follow the current destination automatically. A backfill can expose an entire archive to a different recipient after a single settings edit, so changing the URL or script path pauses the run until the user explicitly redirects the remaining work or cancels it. Credential rotation alone preserves the recipient.
