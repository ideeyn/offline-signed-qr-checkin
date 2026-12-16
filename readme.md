# Offline Rotating Signed QR for Check-ins (Flutter + .NET 10 + SQL Server)

Users checking into basements or thick-walled buildings often hit weak/random mobile signal right at the front-desk. 

The previous vendor-work is combination of two troubles. So you have `site's static-QR` (which is trivial to defeat by sharing or forging) and the `user need to scan` that with their phones (while signal might be dead). It has the worst combination possible, optimized for invalid users instead of the valid one --I will explain this in next section.

The connectivity issue is only on the user side, while frontdesk already have a guaranteed internet through LAN cable.

**So I reverse the flow.** Now `user generate the QR` possibly offline, while the `frontdesk scans` it and hit the API.

> This is just an architecture reference snapshot (not a runnable or maintained template). I stripped all company identifiers and domain-specific metadata on purpose.

---

## Context & Constraints

### what was breaking

As said before, vendor's work combines 2 troubles at once. It's surprisingly the `worst combination possible` in our case --you could just make the site's QR rotate for example, or make the user to have online rotating QR, or whatever you do, that could narrow the trouble into 1 instead of 2-side troubles.

**Valid users have high failure rate** during scan -- estimated up to ~30% from front-desk reports (you'd expect this to happen at least once for every 4-10 visits) due to internet connection randomness. Andd when the site has `2k` visitors, you guess what kind of mess in the front-desk and how much queue-time increase then. This, could affect site's retention, and draining site's income in advance.

**Invalid users have high success rate** which is funny, means the previous vendor work is `optimized for invalid users` instead of the valid one. Since the site-QR is static for the whole year, all you need is just to know the QR payload and then re-forge it using online QR-generator tools, or just simply take a photo of it (frontdesk won't notice it, they will think you're just doing regular scan), and voila. you can now do the `checkin from everywhere outside the site`. It was happening, some got caught and others just go with it (and no way we know systematically). All you might notice is, compared to the recorded checkin, you might go to the site and wonder why likely the site has less crowd compared to what you'd expect? Or, the frontdesk report that a checkin happened while nobody in queue --if the frontdesk wills to report, you know, peoples would avoid any trouble especially if no system enforces it.

To illustrate the asymmetry behind `high success rate` vs `high failure rate`: if `600/2k valid users` hit signal drops, that's `30% failure`. Meanwhile, `50/50 invalid users` outside our thick-walled sites have zero signal constraints and full access to the static-QR -- effectively `~100% success`.

### Why this need a fix?

Previous flow was done and tolerated, because it had low stakes. Now, the checkin data is about to feed retention &report (now management really need the data honesty due to newer company direction) and some user-facing features including gamification. So, fairness should be applied here, enforced, and optimized.

### So what is the goal?

Drop the `failure rate for valid users` to avoid frustation in real sites. Kill the `success rate for invalid users` by making it too expensive to trick.

### Team size is?

From the entire IT department, only 2 persons assigned to this task. First is `me` the backend-guy that do the API, DB integration, and critical wiring to FrontEnd (including the mvp creation). Second is an `FE guy`, that do the UI finalization (applying the UX polishes & animations), QA testing, deployment and documentations.

I also act as `technical lead` in this project, reporting to the IT manager.

### time Constraints

This is just part of the bigger project about checkin matrics and related features. the overall project deadline is 3 months, so I managed this reverse-flow to fit inside the project schedule to about 2 weeks --including testing-- while still working on other projects and tasks.

### Site constraints

Not all site has QR scanner tool. The tool will be distributed gradually to all sites, the spare tool will also be distributed gradually (different schedule from the main tool distribution). Means, I should still support the old flow for weeks until all sites finally received their tools and the spares.

### security constraints

Since we're about to trust offline QR, several things should be done to make tampering too expensive:
- make the QR rotates fast enough, so shared QR will just quickly becomes obsolete
- ban screenshot in the QR page
- add trusted-time service against time-tampering cases.
- add debouncer and potentially idempotency key, because well, the scanner is scanning multiple times in a few seconds. making sure a scan won't be duplicated for a single user.

---

## Architecture & Flow

Here is how the previous flow works in disaster:

```mermaid
flowchart LR
    VALID["Valid User 
    (On-Site)"] -->|"Scans"| STATIC_QR["Site Static QR 
    (Same All Year)"]
    STATIC_QR --> BAD_NET["Weak / Dead 
    Mobile Signal"]
    BAD_NET -->|"~30% Dropped"| FAIL["Failed Scan. Delay-increase
    in Front-Desk Queue"]
    BAD_NET -->|"~70% Passes"| OLD_API["Legacy API"]

    INVALID["Invalid User 
    (Off-Site)"] -->|"Photo / Online QR Gen"| FORGED["Forged Static QR"]
    FORGED ~~~ BAD_NET
    FORGED -->|"site internet issue doesn't apply, 
    ~100% Passes"| OLD_API
    OLD_API --> DB_OLD["Check-In Recorded 
    (Real + Fake Mixed)"]

    INVALID ~~~ DESK["Front-Desk PC (Guaranteed LAN)
    sits as useless in the flow"]
```

And here is how my new flow fixes the troubles:

```mermaid
flowchart LR
    INVALID["Invalid User (Off-Site / Spoof)
    Too expensive to break in"] ~~~ PHONE
    VALID_BAD["Valid User 
    (Bad / No Internet)"] --> PHONE
    VALID_OK["Valid User 
    (Internet Fine)"] --> PHONE

    subgraph PHONE["User Phone (Flutter)"]
        direction TB
        SYNC["Initial Syncs"]
        CLOCK["Time-Tamper Guard"]
        SIGN["Signature"]
        ROTATE["Quick Rotating 
        Mechanism"]
        NO_SS["Anti-Screenshot"]
        SYNC ~~~ CLOCK ~~~ SIGN ~~~ ROTATE ~~~ NO_SS
    end

    PHONE -->|"Optical 
    Scan"| DESK["Front-Desk PC 
    (LAN cable)"]
    DESK -->|"Guaranteed 
    connection"| SERVER

    subgraph SERVER["Backend (.NET + SQL Server)"]
        direction TB
        DECODE["Signature check"]
        TIME["time check"]
        MUTEX["Per-User Mutex 
        (sp_getapplock)"]
        DEBOUNCE["last-scan check 
        / debouncer"]
        DECODE ~~~ TIME ~~~ MUTEX ~~~ DEBOUNCE
    end

    SERVER --> RECORDED["Check-In Recorded 
    (Valid Only)"]
```

---

## Key Patterns

You might already see some tradeoffs, depends on your backgrounds. But it will be the last section's topic, so bear with me. Let me just go with the `how` in this section:

### 1. Offline Drift-Safe UTC Clock (`TIME_TRUSTED`)

Instead of trusting `DateTime.now()`, I capture a **3-part anchor** once when the phone is online:
- `server_past` -- the real UTC time from the server (the source of truth).
- `uptime_past` -- the OS monotonic boot uptime (ticks upward continuously, and the user cannot edit it in phone settings).
- `device_past` -- whatever the phone's wall clock claimed at that exact same moment.

Later when offline, I advance `server_past` strictly by how much `uptime` moved (`uptime_delta`). The wall clock's only job is tamper detection: both `device_delta` and `uptime_delta` must be similar -- if they drift apart, I suspect the user touched their clock, and then the app will refuse to generate a QR until it do online sync again:

```dart
final deviceDelta = DateTime.now().millisecondsSinceEpoch - past.devicePast;
final uptimeDelta = uptimeNow - past.uptimePast;

// Device wall clock moved independently of monotonic uptime -> tamper detected
if (uptimeDelta < 0 || (deviceDelta - uptimeDelta).abs() > timeDriftToleranceMs) {
  return _sync(); // never fall back to DateTime.now()
}

return DateTime.fromMillisecondsSinceEpoch(past.serverPast + uptimeDelta, isUtc: true);
```

- For the QR countdown UI, I use a monotonic `Stopwatch` instead of wall-clock deadlines -- so turning the clock back can't freeze a dead QR behind a happy timer (it was a bug back then). This is just an UI optimization actually, even if somewhat the UI still freezes a dead QR, the server will still reject it anyway.
- The background resync is done optionally whenever online, to absorb natural quartz clock drift without blocking offline opens.

### 2. Compact Rotating Signed QR (`session_key` + Compact UTC)

Long QR payloads become dense and hard for cheap front-desk scanners to read under lobby glare. So I pack only the essential fields into one short string and sign it cryptographically with `HMAC-SHA256`, with user's `session_key` and `TIME_TRUSTED` as lock:

```text
Conceptual layout (before cosmetic shuffling):
compact_utc_time + hmac_sha256_sig + meta_flags + user_ref + optional_ui_label
```

- **Per-user `session_key` signature**: I sign the payload with `HMAC-SHA256` using the user's `session_key` cached at login -- no global master key baked into the app binary. Decompiling the app still can't forge another user's QR, and revoking a session in DB immediately kills offline QRs for that device.
- **Compact UTC time**: I compress the UTC timestamp using a custom alphabet instead of a full ISO string. Using `UTC` everywhere means zero timezone headache between user phones and multi-region counters.
- **Cosmetic scrambling (psychology, not the security boundary)**: The real security is `HMAC-SHA256` + `session_key` + the server's UTC expiry window. On top of that, I scramble the character positions purely for deterrence. The old is just a static `"SITE-A"` QR that anyone could read and recreate in 5 seconds with any online tools, and anyone curious enough will just go commit that on first impression (literally me weeks before finally got assigned to the app, and yes I succeeded). In contrast, scanning my new QR with a normal phone camera will shows opaque noise like `jvn43gJNVsd0[^f3n#vO0efn3` that mutates completely on the next refresh, killing the urge to even try forging it on first impression.

### 3. `.NET 10` Constant-Time Decoder + SQL `sp_getapplock` Check-In Mutex

When the counter scans the QR:
1. `.NET 10` unshuffles the string, resolves the user's active `session_key`, verifies the HMAC using `CryptographicOperations.FixedTimeEquals`, and checks that the UTC timestamp sits within a tight server-side validity window.
2. SQL Server acquires an exclusive transaction-scoped **`sp_getapplock`** (`'checkin_' + @user_uid`), **refreshes the server timestamp *after* waiting for the lock**, then enforces a `rapid-scan debouncer` and `minimum-interval guard` before committing.

```sql
DECLARE @lock_res VARCHAR(100) = 'checkin_' + CAST(@user_uid AS VARCHAR(36));
DECLARE @lock_result INT;

BEGIN TRY
    BEGIN TRAN;
    EXEC @lock_result = sp_getapplock
        @Resource    = @lock_res,
        @LockMode    = 'Exclusive',
        @LockOwner   = 'Transaction', -- auto-released on COMMIT or ROLLBACK
        @LockTimeout = @lock_timeout_ms;

    IF @lock_result < 0 RAISERROR('Busy, retry scan', 16, 1);

    -- Refresh time AFTER potential lock wait so debouncer timestamps stay exact
    SET @now_utc = SYSUTCDATETIME();

    SELECT TOP (1) @last_scan_at = ISNULL(check_out_at, check_in_at)
    FROM dbo.t_checkin
    WHERE user_uid = @user_uid
    ORDER BY id DESC;

    IF @last_scan_at IS NOT NULL AND DATEDIFF(SECOND, @last_scan_at, @now_utc) < @debounce_seconds
        RAISERROR('Duplicate scan ignored', 16, 1);

    -- ...insert/update check-in row
    COMMIT TRAN; -- releases sp_getapplock
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN; -- also releases sp_getapplock on any failure
    -- then do a select to feed the API and then UI back here.
END CATCH
```

Ok now let's summarize what I solved, and what tradeoffs I did accepted:

---

## Verification

- **Offline check-in / airplane-mode**: Make sure you opened the app while online at least once before. then, put phone in `airplane mode`, and just open the QR page (and optionally wait for 1-2 refreshes). It will scan cleanly at the site's front-desk.
- **Clock-tamper test**: Manually shift phone clock forward or backward while offline. App will detect drift and blocks QR generation until online re-sync.
- **Screenshot replay**: OS screenshot protection blocks captures on Android/iOS -- even if photographed with another camera, the QR expires within seconds at the server anyway.
- **Multiple-scan concurrency**: This was done in multiple layers. In the front-desk app, we checked the logs and see the scans is happening multiple times in only 2 seconds, but then the real call is only happening if the previous call is done, so API got less exposure to the blast by adding serial calling mechanism in FE. As for the BE itself, checked using script against both `endpoint` and `direct procedure call`, they all fail except when `no lock` and `no previous record` in enforced interval period

---

## Tradeoffs & Known Limits

Moment of honesty. I know, this architectural decision won't apply in all cases. In our case, this solved all the problems with some notes:

- **Not for financial transactions (rooted devices)**: `TIME_TRUSTED` defeats casual wall-clock editing, **but** a rooted device, custom ROM, or debugger hooking monotonic uptime can bypass client-side clock checks. For money/vouchers, I'd force an online challenge-response instead. In our case here, we'd still strongly `consider UX` (while keeping the data to have `maximum honesty it could`), and that's why I added the offline capability.
- **A really-tiny amount of users might not be able to show the QR**: Edge-cases, due to `TIME_TRUSTED` service. They are: (1) user that re-booted his phone and never open the app after, and the time he open he has no internet. then front-desk might just ask him to find proper connection (really rare). (2) user that don't open the app for so long time that quartz drift passed app's tollerance. but at this rate likely user session was expired already anyway.
- **This is not 100% honesty proof**: Because, again, the initial direction is `UX-first` while `maximizing honesty` as possible. for `100% honesty` just go `full-online`. Here what it takes to break this architecture (and why I said it's too expensive to break):
    - A) You can break in realtime by opening the QR page in your main phone, then do a videocall using your secondary phone. Your friend in our site front-desk could then point that videocall to our scanner. Ofcourse, try to act not suspicious in front of our front-desk staffs. If the argument is you could cooperate with the staff, then yes you could also cooperate with the staff to leak the entire user data, this is less about QR concern anymore.
    - B) You technically still can forge the QR by doing brute-force guessing the full QR-string (good luck with the `HMAC` part). But again, the scanner is only living in our site front-desk. How long you would stand-up there to check before the staffs suspect you?
    - C) You could just give your credentials to your friend, and let him log into your account. Yes, but first, even the big techs including Google Microsoft Facebook don't really have the way to 100% confirm the actor is really the account owner if the account owner simply gave the access anyway. And second, in our case, good luck answering our staff questions when they see your face doesn't match what's on their screeen.
    - D) Because `session_key` has to live on the client for offline signing, a technical owner (like, intercepting their own login response via a local proxy without cert pinning) could extract their *own* key and script valid QRs for their own account -- bypassing `TIME_TRUSTED` and screenshot blocks. Anyway they still cannot forge *another* user's QR, and remote check-in from home is still dead -- they still need to physically go to our site front-desk.

---

## Repository Layout

- [dart/time_trusted.dart](dart/time_trusted.dart) -- Conceptual mock of the offline drift-safe UTC clock triple (`server_past`, `uptime_past`, `device_past`).
- [dart/qr_signer.dart](dart/qr_signer.dart) -- Conceptual mock of the compact rotating HMAC-SHA256 QR generator (`session_key` + compact UTC + index shuffling).
- [net/qr_decoder.cs](net/qr_decoder.cs) -- Conceptual `.NET 10` matching decoder (`FixedTimeEquals`, tight UTC window).
- [sql/checkin_qr_proc.sql](sql/checkin_qr_proc.sql) -- Conceptual SQL Server `sp_getapplock` check-in mutex, post-lock time refresh, and scan debouncer.
- [assets/](assets/) -- Optional sanitized flow visuals.
