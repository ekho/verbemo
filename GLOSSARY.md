# Meeting recordings

Verbemo keeps the results of working with a recording as versions of the same meeting.

## Language

**Full version** — The first version of the meeting, containing the transcript of the untrimmed recording and its summary when available.

**Fragment version** — A new transcript and summary for one continuous part of the original recording. Its timestamps refer to the original recording.

**Trim markers** — The start and end of the meeting’s currently selected interval. The meeting remembers these positions independently of which version is open.

**Event action** — A named script or webhook that the user assigns to one or more meeting events. Several actions can respond to the same event.

**Webhook snapshot** — The meeting data selected for one webhook as it existed when the event occurred. Later edits to the meeting do not change this snapshot.

**Webhook delivery** — The sending of one **webhook snapshot** to one webhook. Repeated attempts belong to the same delivery and use the same snapshot.

**Webhook destination** — The address and authentication settings of an event action at the time of each delivery attempt.

**Backfill** — A one-time submission of existing meetings from a user-selected time period to an enabled **event action**.

**Backfill run** — One confirmed **backfill** for a single **event action**. A meeting can contribute several events to the same run.

**Recipient** — The webhook URL or script path chosen for an **event action**. Changing credentials alone keeps the same recipient.

**Success marker** — A record that an **event action** successfully submitted a version of a meeting result to a **recipient** for a given event type.
