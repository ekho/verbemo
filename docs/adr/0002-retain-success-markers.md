# Keep success markers independently of delivery history

The webhook journal expires and the script log records failures, so neither can reliably identify past successes over the lifetime of a meeting. Keep compact, content-free success markers scoped to the action and recipient for both ordinary and backfill events until the meeting or action is deleted. This lets users clear delivery bodies and still skip previously submitted results while allowing changed results through.
