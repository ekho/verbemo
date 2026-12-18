# Use current meeting data for backfill

Backfill sends each applicable subscribed event type once per meeting using the current data and the selected action's settings. This lets users populate a new integration without reconstructing past edits or depending on expiring delivery snapshots. Retrying an existing webhook delivery still uses its original snapshot.
