# iMessage Wrapped 2026: Metrics Spec (v1)

This is the contract between the extractor and the design. The extractor writes exactly the `stats.json` described here, and the design reads only these fields. `stats.sample.json` is a filled-in fake example to use in Claude Design.

**Mode tags:** **M** = metadata only (default). **T** = needs `--with-text`.

---

## 0. Global rules

### Time
- **Window:** `2026-01-01 00:00` local time up to the moment of the run. `meta.window_end` records when that was.
- **Comparison window ("vs 2025"):** the same calendar span one year earlier, so a run on Dec 7 compares Jan 1–Dec 7 with Jan 1–Dec 7.
- **Conversion:** `message.date` is nanoseconds since 2001-01-01 UTC. Convert it to the Mac's local timezone, and assign every "day" and "hour" in local time.
- **Late night** is 00:00–04:59 local time.

### What counts as a message
A row in `message` counts when all of these hold:
- `associated_message_type = 0`. Tapbacks are counted separately, in §9.
- `item_type = 0`. This leaves out group renames, members joining or leaving, and similar events.
- It isn't unsent (`date_retracted` is 0 or NULL).
- It is linked to a chat through `chat_message_join`.

Edits count once. Messages that are only an attachment count.

### Who counts as a person
- **Merging handles:** every handle (phone or email) is matched to an AddressBook record. A record's phone numbers and emails merge into **one person**. Phone numbers are normalized to E.164, with +1 assumed when the country code is missing.
- **Unknown handles** (not in your contacts) become their own person, labeled `"(•••) •••-1234"` (only the last 4 digits). They count in the totals and in `totals.people`, but they're never ranked or named on a slide: a number you never saved isn't someone the story should call out.
- **Excluded from all rankings** (but still in the totals):
  - Short codes: handles that are all digits with 6 or fewer of them, such as 2FA and shipping alerts.
  - One-way senders: handles you sent zero messages to in the window.
  - Your own handles.
- **Display name:** the contact's first name. When two people in the output share a first name, add their last initial. `initials` is used for redaction.

### Chats
- A **DM** has `chat.style = 45`. A **group** has `chat.style = 43`.
- **"Messages exchanged" with a person** means DM messages only, both directions. Group activity is ranked separately in §5.

### Conversations and replies
- **Conversation:** a run of messages in one chat where no gap is 4 hours or longer. The **starter** is whoever sent its first message.
- **Turn:** a run of messages in a row from the same sender within a conversation.
- **Turn (DMs, §7):** a run of messages from one side with no gap of 4 hours or longer.
- **Reply:** in a DM, the first message from the other side after a turn, within 24 hours. **Reply latency** is the time from the *last* message of that turn to the first message of the answer. It only counts when the turn being answered came after **30 minutes or more of quiet** (or is the first in the window), so rapid back-and-forth doesn't set the number.
- **Opener:** a DM turn that starts a conversation (4+ hours after the last message, or the first in the window). It's **ignored** when the other side sends nothing within 24 hours of its last message. Openers in the last 24 hours of the window with no answer yet aren't counted.

### Minimums to show a slide
Every top-level section (`intro`, `totals`, `top_people`, and so on) carries an `available` boolean, and the front end skips any slide where it's false. When it's false, the extractor leaves out the rest of that section. The thresholds are listed per slide below. Per-person stats need at least 50 messages exchanged unless stated otherwise.

### Not output, ever
Raw message text (except the opt-in **T** fields, and even those are totals or single short tokens). Full phone numbers. Email addresses. Attachment file names or paths. GUIDs. The contents of any individual message.

---

## 1. Intro: first text of the year
| Field | Definition |
|---|---|
| `intro.first_sent.person` | Person ref (see §16) for the recipient of the first message *you sent* in the window. For a group, the group's name. |
| `intro.first_sent.at` | Local ISO timestamp. |
| `intro.first_sent.is_group` | bool |
| `intro.first_sent.text` | **T** only. The message itself, cut to 80 characters. |

**Show if:** you sent at least 1 message.

## 2. The big number
| Field | Definition |
|---|---|
| `totals.sent`, `totals.received` | Message counts, all chats. |
| `totals.total` | sent + received |
| `totals.prev_total` | The same total for the comparison window. |
| `totals.change_pct` | (total − prev) / prev, rounded to a whole number. Null when prev = 0. |
| `totals.per_day` | total ÷ days in the window, 1 decimal place. |
| `totals.people` | Distinct ranked people you exchanged messages with. |
| `totals.busiest_day.date` / `.count` | The local date with the most messages (all chats), and how many. |
| `totals.busiest_day.top_chat` | Display string: the person's name or the group's name that made up most of that day. |

**Show if:** total ≥ 100.

## 3. Top 5 people
`top_people.items[]`: up to 5 entries, ranked by messages exchanged.

| Field | Definition |
|---|---|
| `rank` | 1–5 |
| `person` | Person ref |
| `exchanged`, `sent`, `received` | DM counts |
| `share_pct` | exchanged ÷ all ranked DM messages × 100, 1 decimal place |
| `top_hour` | The hour (0–23) with the most messages between you two. |

**Show if:** at least 3 people qualify.

## 4. Your #1
`number_one`: the rank-1 person from §3.

| Field | Definition |
|---|---|
| `person` | Person ref |
| `share_of_sent_pct` | Your DM messages to them ÷ all your DM messages sent × 100 |
| `streak.days`, `.start`, `.end` | Longest run of consecutive local days where **both** of you sent at least 1 DM. |
| `late_night_pct` | Share of your messages together sent between 00:00 and 04:59. |
| `biggest_day.date`, `.count` | Your busiest day together. |
| `texting_since` | Year of the earliest message ever in your DM. The year only, so "texting since 2019". |

**Show if:** §3 is shown.

## 5. Group chats
| Field | Definition |
|---|---|
| `groups.count_active` | Groups with at least 10 messages in the window. |
| `groups.top.name` | `display_name`, or "You, Maya, Jordan +3" built from the members' first names. |
| `groups.top.messages` | All members' messages in the window. |
| `groups.top.members` | Member count, including you. |
| `groups.top.your_rank` | Your rank by messages sent among the members (1 = biggest yapper). |
| `groups.top.your_share_pct` | Your share of the group's messages. |
| `groups.top.loudest` | Person ref for the member with the most messages (could be you: `"self"`). |
| `groups.top.leaderboard[]` | Who sent the most in that group: the top 3 by messages, plus you if you're not in it, as `{rank, person, messages, pct}`. `person` is `"self"`, a person ref, or null for someone not in your contacts. Ties: you first, then by key. `pct` is their share of the chat, 1 decimal place. |
| `groups.ranked` | Up to 5 active groups, most messages first: `name`, `messages`, `members`, `your_share_pct`. |
| `groups.group_share_of_sent_pct` | Your group messages ÷ all your messages sent. |

**Show if:** count_active ≥ 1.

## 6. Your clock and the topography
| Field | Definition |
|---|---|
| `clock.hours[24]` | Messages per local hour (sent + received, all chats). |
| `clock.peak_hour` | The busiest hour from the array. |
| `clock.late_night_pct` | Share of *sent* messages between 00:00 and 04:59. |
| `clock.label` | Copy hook picked from peak_hour: `early_bird` (5–9), `nine_to_five` (10–16), `evening` (17–21), `night_owl` (22–4). |
| `clock.week_hour[7][24]` | Monday-first grid of message counts. |
| `topography.days` / `.hours` | Grid size: 366 × 24. |
| `topography.grid` | Messages per (day of year, hour), flattened row-major (day then hour). The front end smooths it with a Gaussian and draws contours with marching squares. |

**Show if:** total ≥ 100.

## 7. Reply speed and left on read (DMs, ranked people with at least 10 reply events each way)
| Field | Definition |
|---|---|
| `replies.your_median_sec` | Your median reply latency across everyone. |
| `replies.fastest_to_you` | Person ref + `median_sec`: who answers you fastest. |
| `replies.you_fastest_to` | Person ref + `median_sec`: who you answer fastest. |
| `replies.you_slowest_to` | Person ref + `median_sec`: who you leave waiting longest. |
| `replies.left_you_on_read` | Up to 3 of `{person, ignored, openers, pct}`: of the conversations you opened with them, the share they ignored. Needs 10+ openers and 3+ ignored. Highest share first, then most ignored. |
| `replies.you_left_on_read` | The same the other way: their openers you ignored. |

**Show if:** at least 3 people qualify.

## 8. Who starts it
| Field | Definition |
|---|---|
| `starts.your_pct` | Share of DM conversations with ranked people that you started. |
| `starts.by_person[]` | For each person in the top 5: person ref + `you_start_pct`. |
| `starts.double_texts` | Times you sent a new turn after 30 minutes or more with no reply in between. |
| `starts.most_double_texted` | Person ref + `count`. |
| `starts.avg_msgs_per_turn` | Average number of messages in each turn you send, 1 decimal place. |

**Show if:** at least 30 conversations.

## 9. Tapbacks
Types are counted by `associated_message_type`: 2000 ❤️, 2001 👍, 2002 👎, 2003 😂, 2004 ‼️, 2005 ❓, 2006 custom emoji (`associated_message_emoji`). Removals (3000–3006) are subtracted from additions of the same type, sender and target.

| Field | Definition |
|---|---|
| `tapbacks.sent_total`, `.received_total` | Net counts. |
| `tapbacks.your_top` | `{type, emoji, count}` for your most-used tapback. Custom emoji tapbacks are grouped by emoji. |
| `tapbacks.by_type_sent` | Map of type to count. |
| `tapbacks.biggest_fan` | Person ref + `count`: who sent you the most ❤️ (DMs and groups). |
| `tapbacks.emphasized_sent` | Count of ‼️ you sent. |

**Show if:** sent_total ≥ 20.

## 10. Your texting type and badges

### Your type (one of 4)
Two plain questions decide it:
1. **Who usually texts first?** You do if you start at least 50% of conversations (`starts.your_pct`).
2. **How fast do you reply?** Fast if your median reply is 5 minutes or less (`replies.your_median_sec`).

| | **You reply fast** | **You reply slow** |
|---|---|---|
| **You text first** | **Typing…** You start the conversation and keep it going. | **Do Not Disturb.** You text first, then disappear for a while. |
| **They text first** | **Instant Reply.** People reach out, and you answer right away. | **Left on Read.** People reach out, and you reply when you're ready. |

Each type comes with an iMessage visual for the design to use: the typing bubble (•••), the Do Not Disturb moon, a "Delivered" or instant bubble, and a "Read 2:14 AM" receipt. The one-liners keep Left on Read friendly so it's still something people want to share.

Under the name, the slide always shows the two facts in plain words, so the type explains itself:
> You text first **57%** of the time · You usually reply in **about 4 minutes**

| Field | Definition |
|---|---|
| `persona.type` | `typing`, `do_not_disturb`, `instant_reply` or `left_on_read` |
| `persona.texts_first_pct` | Same as `starts.your_pct`. |
| `persona.reply_median_sec` | Same as `replies.your_median_sec`. |
| `persona.badges[]` | See below. |

### Badges (up to 3)
Small extras on the same slide. Each one is earned by crossing a line and is shown with its stat. When you earn more than 3, the ones furthest past their line win.

| id | Badge | Earned when | Shown as |
|---|---|---|---|
| `late_night` | Late-Night Texter | at least 20% of your texts are sent between midnight and 5am | "24% of your texts were after midnight" |
| `group_chat` | Group Chat Regular | at least 45% of your texts go to groups | "52% of your texts went to group chats" |
| `tapbacks` | Tapback Fan | 1 tapback or more for every 4 texts you send | "You reacted 3,657 times" |
| `double_texter` | Double Texter | 5 or more double texts per 100 texts you send | "You double-texted 1,186 times" |
| `bursts` | Rapid-Fire Texter | 3 or more texts in a row on average | "You send 3.2 texts in a row on average" |
| `photos` | Photo Sharer | 1 photo or video for every 10 texts you send | "You sent 2,713 photos and videos" |

`persona.badges[]` holds up to 3 of `{id, ratio, value}`, strongest first. `ratio` is how far past the line (1.0 = just made it), and `value` is the stat in the "Shown as" column.

**Show if:** always. There's always a type; badges may be empty.

## 11. Texting Twin (**T** only)
The person who **writes** most like you. Each person's style comes from every text they sent you (DMs and groups); yours from every text you sent.

- **Style:** average length in characters, emoji per text, laughs per text, laugh mix (`lol`, `lmao`, `haha`, 💀, 😭), share of texts starting with a lowercase letter (of those starting with a letter), share ending in a single `.`, texts per DM turn, and median reply latency (§7, when they have 5+ replies).
- **Similarity per trait:** rates use √(smaller ÷ larger) (1 when equal); shares use 1 − |a − b|; the laugh mix uses 1 − ½·L1 of the two distributions. Reply latency compares `median + 30` seconds. The score is the plain average.
- **Candidates:** ranked people with 200+ messages exchanged and 100+ texts with words, not your #1, so the twin is a surprise.

| Field | Definition |
|---|---|
| `twin.person` | Person ref with the highest score. |
| `twin.match_pct` | score × 100, rounded. |
| `twin.shared[]` | Up to 3 of `{id, value}`, in this order: `laugh` (same top laugh, both 10+ laughs; value is its name), `emoji` (same top emoji, 5+ each; value is the emoji), `lowercase` (both ≥ 60%) or `capitals` (both ≤ 30%), `bursts` (both ≥ 1.8 texts per turn) or `one_text` (both ≤ 1.3), `short` (both ≤ 25 chars) or `long` (both ≥ 60), `fast` (both replies ≤ 2 min) or `slow` (both ≥ 30 min), `periods` (both end 30%+ of texts with a period). `value` is null for the rest. |

**Show if:** text mode, you sent 100+ texts with words, and at least 3 candidates.

## 12. Time Machine
| Field | Definition |
|---|---|
| `time_machine.new_in_top10[]` | Person refs in the 2026 top 10 who weren't in the 2025 top 10 (2025 uses the same window). |
| `time_machine.biggest_climber` | Person ref + `from` and `to` ranks. Includes people unranked in 2025, recorded as `from: null`. |
| `time_machine.years_of_history` | Years since the earliest message in the database. |

**Show if:** the comparison window total is at least 100.

## 13. Attachments
| Field | Definition |
|---|---|
| `attachments.photos_sent` / `_received` | `mime_type LIKE 'image/%'`, not counting stickers (`is_sticker = 1`) |
| `attachments.videos_sent` / `_received` | `video/%` |
| `attachments.voice_memos_sent` / `_received` | `message.is_audio_message = 1` |
| `attachments.links_sent` | `balloon_bundle_id` is the URL balloon provider |
| `attachments.top_sharer` | Person ref + `photos`: who sent you the most photos and videos. |

**Show if:** photos + videos ≥ 10.

## 14. Words (**T** only)
Text comes from `text`, falling back to a decoded `attributedBody`. It's processed in memory. Only these totals are kept:

| Field | Definition |
|---|---|
| `words.top_emoji[]` | Your 5 most-sent emoji, as `{emoji, count}`. |
| `words.slang[]` | Up to 5 of `{word, count}`: your most-used slang and texting abbreviations (a fixed list: fr, ngl, lowkey, tbh, istg and so on; see `SLANG` in text_stats.py), 15+ uses each, most first. Repeated letters are squeezed, so "brooo" counts as "bro". Laughs are counted separately. |
| `words.laughs` | `{lol, lmao, haha, skull, sob}`: your sent counts. `haha` matches `ha(ha)+`, `skull` is 💀, `sob` is 😭. |
| `words.longest` | `{chars, person, date}`: your longest sent message, by length only. Never its text. |

**Privacy guard:** no token appears unless you sent it at least 15 times.
**Show if:** `--with-text` was used.

## 15. Share card
This slide needs no new fields. It uses `totals.total`, `persona.type`, `top_people.items` and, on the right, up to four of `groups.top.name`, `replies.your_median_sec`, `words.slang[0]`, `words.top_emoji[0]` and `starts.your_pct`. A toggle swaps names for initials (and drops the group name, which can contain names).

## 16. Person ref
Wherever a "person ref" appears above, it means:
```json
{ "id": "p_07", "name": "Maya", "initials": "MC", "known": true, "hue": 212 }
```
- `id` is stable within one file only. It's an index, not a hash of the phone number.
- `known` is false for unknown numbers, where `name` is the masked number.
- `hue` (0–359) is derived from the id. Every card for that person uses it, so each person keeps a consistent color.
- `"self"` is used where you are the answer, for example the loudest member of a group.

## 17. File-level fields
```json
"meta": {
  "schema": 1,
  "year": 2026,
  "window_start": "2026-01-01T00:00:00-05:00",
  "window_end": "2026-12-07T21:14:00-05:00",
  "timezone": "America/New_York",
  "text_mode": false,
  "owner_name": "Alex",
  "earliest_in_window": "2026-01-01T00:00:41-05:00"
}
```
`owner_name` is the first name from the "Me" card in AddressBook, or null. The sample file also carries `"sample": true`, which the real extractor never writes.

---

## Edge cases to handle
- **#1 person is an unknown number.** Still rank them; they show with the masked label.
- **Several handles for one person, some unmatched.** Merge only through AddressBook. Don't guess.
- **Group with no display name and over 5 members.** Use "You, A, B +N".
- **Messages app setup moved to a new Mac mid-year.** The window may have gaps. Nothing needs fixing, but `meta.earliest_in_window` records the earliest message so the UI can avoid odd claims.
- **iCloud "Messages in iCloud" turned off.** The DB holds only this Mac's history, so totals may come out low. The front end shows a quiet note when `totals.total` is under 1,000.
- **Reactions to messages in groups** count in tapbacks but not in DM reply stats.
- **Business chats and RCS.** Counted like any other handle; the short-code rule catches most of the noise.
