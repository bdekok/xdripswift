# LibreView upload

xDrip4iOS can send the 15-minute history of a directly connected Libre 2 to the user's
own LibreView account, and the insulin doses imported from a NovoPen. LibreView has no
public upload API, so the app signs in the way Abbott's LibreLink app does. Abbott doesn't
support this.

Part 1 is for checking that the readings arrive and are right. Part 2 is for whoever
continues the work.

## What has been checked

Update this table as checks are done.

| Check | State |
| --- | --- |
| Automated tests, using a fake LibreView server | Passed 2026-12-25 |
| Signing in to a real LibreView account | Works, reported by the user 2026-12-25 |
| Readings arrive correctly | Reported by the user 2026-12-25. Upload log not yet compared with the libreview.com download for a full day |
| Values compared with the Libre app | Not done |
| NovoPen doses visible on libreview.com | Not done |
| Correcting or deleting a dose that was already sent | Not done |
| Hospital sees the same report | Not done |
| Libre 3 | Not built |

# Part 1: Checking it yourself

## 1. Turn it on

1. Open **Settings > Sharing and Services > LibreView**.
2. Fill in the username and password of your LibreView account, and its country (NL).
3. Tap **Check Sign-In**. Status should say **Signed in**.
4. Turn on **Upload to LibreView** and write down the time. Nothing older is sent.
5. Open the Libre app and check whether it is still signed in. LibreView may sign it out.

If Status says **Sign-in refused**, the app stops trying so that your account doesn't
get locked. Correct the login, or tap Check Sign-In again.

## 2. Did the readings arrive?

Do this after a few hours, and again after the first full day.

**Sent** in the app isn't proof: LibreView can accept an upload and still drop the
readings. Only libreview.com shows what was kept.

1. In xDrip4iOS, tap **Share Upload Log** to get the list of what was sent.
2. On libreview.com, sign in and choose **Download Glucose Data**.
3. Pick about ten readings from the log, including a high, a low and one at night. Find
   each one in the historic glucose column of the download.

Allow for these differences:

- The log is in UTC. LibreView uses local time, so in the Netherlands add one hour in
  winter and two in summer.
- The log is in mg/dL. Divide by 18 for mmol/L. A difference of 0.1 mmol/L is rounding.

Good: the same value at the same time, about 96 historic readings for a full day, and no
quarter hour that appears twice.

Gaps: each Bluetooth message holds only the last three history values, so a connection
loss of more than about 45 minutes leaves a gap. The first hour of a sensor is also empty.

## 3. Are the values right?

Step 2 only proves that LibreView holds what xDrip4iOS calculated. xDrip4iOS uses its own
formula for the Libre 2, so compare it with Abbott's app as well.

1. Over one sensor, scan with the Libre app about six times: two early, two halfway and
   two near the end. Include a high, a low and a night. Scan when the arrow is flat,
   because the two apps don't report exactly the same moment.
2. After each scan, check that xDrip4iOS still receives readings and that its alarms
   work. The Libre app may take over the Bluetooth connection.
3. In the LibreView download, compare each scan (scan glucose column) with the readings
   just before and after it in the upload log.

Look for a shift in one direction, not for single differences. As a rule of thumb, an
average difference within 5 mg/dL (0.3 mmol/L) is fine. That limit is a suggestion, not
medical advice: agree on one with your doctor. A constant shift of 20 mg/dL (1.1 mmol/L)
changes the estimated HbA1c (GMI) by about 0.5 percentage points.

A scan also makes the Libre app upload its own history for the same hours. Two outcomes
are possible, and we don't know yet which one happens:

- **Each quarter hour appears once.** LibreView kept whichever app sent it first. Where
  the value differs from the upload log, it came from the Libre app, so you can compare
  the two directly.
- **Each quarter hour appears twice.** The serial number column should tell the apps
  apart: the number that also appears before you turned the upload on is the Libre app.
  Compare the two directly, then stop scanning, because doubles may affect the report.

## 4. Insulin from a NovoPen

1. Stop scanning the pen with the Libre app. LibreView may count each dose twice otherwise.
2. Turn on **Include NovoPen Doses**. Only doses given after that moment are sent.
3. After your next injection, scan the pen in xDrip4iOS under **Treatments**. Check that
   the units are right and that test shots are left out.
4. The dose waits 15 minutes, so you can still correct or delete it. It is then sent with
   the next free upload, usually within 10 minutes, while the sensor is connected.
   **Doses Waiting to Upload** goes back to 0.
5. On libreview.com, check that the dose appears once, with the right units and time, and
   as rapid-acting (bolus) or long-acting (basal) insulin.

Try one dose first, and leave the rest until that one is right.

If you correct or delete a dose after it was sent, xDrip4iOS asks LibreView to delete the
old one. We don't know whether LibreView does that, so check it the first time. If the old
dose stays, tell the hospital. Changes to doses older than 30 days aren't sent.

Only doses imported from a pen are sent, not insulin you type in yourself.

## 5. Does the hospital see the same?

Tell them the readings come from xDrip4iOS, because LibreView shows them as coming from
the Libre app. Then have them open your report for a period of full days, and compare
average glucose, time in range and GMI with your own report for the same dates.

## When to stop

Turn off **Include NovoPen Doses** if a dose is wrong or appears twice. Turn off
**Upload to LibreView** if values are shifted, appear twice, or the hospital's
numbers don't match yours. This stops new uploads and clears the waiting ones. It doesn't
remove what LibreView already has, so tell the hospital which dates to ignore.

Don't make treatment decisions from LibreView while this is unconfirmed. LibreView's terms
forbid automated access and allow Abbott to suspend an account without notice.

# Part 2: Continuing the work

Start with the table at the top. If the real account hasn't been tried, ask for the
upload log and the LibreView download, and compare them before changing any code.

## Where things are

| File | Purpose |
| --- | --- |
| [CGMLibre2Transmitter.swift](../xDrip/BluetoothTransmitter/CGM/Libre/Libre2/CGMLibre2Transmitter.swift) | `shareHistoryWithLibreView` passes on each decrypted Bluetooth message |
| [Libre2HistoryDecoder.swift](../xDrip/Managers/LibreView/Libre2HistoryDecoder.swift) | Message to 15-minute history |
| [LibreViewHistoryReading.swift](../xDrip/Managers/LibreView/LibreViewHistoryReading.swift) | One reading and its LibreView record number |
| [LibreViewUploadStore.swift](../xDrip/Managers/LibreView/LibreViewUploadStore.swift) | Waiting readings and the upload log |
| [LibreViewInsulinDose.swift](../xDrip/Managers/LibreView/LibreViewInsulinDose.swift) | Reads pen doses from Treatments |
| [LibreViewInsulinStore.swift](../xDrip/Managers/LibreView/LibreViewInsulinStore.swift) | Remembers which doses were sent, and finds corrections |
| [LibreViewUploadManager.swift](../xDrip/Managers/LibreView/LibreViewUploadManager.swift) | When to upload, status, login storage |
| [LibreViewPayload.swift](../xDrip/Managers/LibreView/LibreViewPayload.swift) | Request bodies |
| [LibreViewClient.swift](../xDrip/Managers/LibreView/LibreViewClient.swift) | Network calls and replies |
| [LibreViewUploadSettings.swift](../xDrip/SwiftUIViews/Settings/Models/LibreViewUploadSettings.swift) | Settings screen |
| [LibreViewUploadTests.swift](<../xDrip Tests/LibreViewUploadTests.swift>) | Tests, which never contact LibreView |

## LibreView's API

Seen directly: the country configuration replies for NL, GB, FR, ES, BE and IT, but not
for DE. Everything else here comes from the source and write-ups of
[Juggluco](https://github.com/j-kaltes/Juggluco),
[GlucoRitm](https://github.com/ionfren/GlucoRitm) and
[nightscout-to-libreview](https://github.com/jmbosque/nightscout-to-libreview). Juggluco is
GPL-3 and nightscout-to-libreview's own code has no licence, so don't copy from them.

- The country configuration returns the server address in `newYuUrl`. For NL that is
  `https://api-c-nl.libreview.io/lsl`.
- Sign in with `POST /api/nisperson/getauthentication`. Upload with `POST /api/measurements`.
- Status 0 doesn't prove that readings were kept.
- Status 20 with `wrongDeviceForUser` means signing in again with `SetDevice: true`.
  `wrongDeviceInToken` or `invalid session` means the session has ended.
- LibreView keeps the first value it gets for a record number.
- More than about one request per four seconds gets blocked (Cloudflare error 1015).

The Libre 2 record number is the last ten serial characters at 5 bits each, shifted left
by 14, combined with the sensor minute. The tests check it against a real one.

Insulin goes in `insulinEntries` with `insulinType` `RapidActing` or `LongActing`. Its record
number is a sequence shifted left by 8, plus 1 for rapid-acting or 3 for long-acting. Juggluco
deletes an entry by sending it again with `"action": "deleted"`. The author of
nightscout-to-libreview says LibreView can't delete data.

## Choices to keep

- **The sensor's own history, not averaged one-minute readings.** It is what the Libre app
  uploads, so the values and times can match.
- **Nothing from before the upload was turned on.** The Libre app may already have sent it.
- **Messages where `age % 15 == 2` are skipped.** The history may or may not have moved on
  at that minute. The next message has the same values.
- **No glucose targets and no sensor registration in the upload.** They could change what
  the hospital sees.
- **One fixed device identifier.** LibreView lists every new one as another device.
- **Insulin has its own switch and starting time.** Doses the Libre app already sent would
  otherwise appear twice, because the two apps use different record numbers.
- **Insulin goes in its own request, after glucose.** Refused insulin can't hold back glucose.
- **A dose keeps its record number when it is sent again.** A corrected dose gets a new one.
- **No insulin is sent while `insulin.json` can't be read.** Starting with an empty file would
  send every dose again.
- **A refused sign-in stops automatic retries.** Repeating it can lock the account.

## Running the tests

Keep local signing on. `CODE_SIGNING_ALLOWED=NO` removes Keychain access, which makes every
LibreView test and several Dexcom Share tests fail with a `storage` error.

```sh
SIMULATOR='platform=iOS Simulator,name=iPhone 17e'
SIGNING=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual CODE_SIGNING_REQUIRED=NO
  AD_HOC_CODE_SIGNING_ALLOWED=YES PROVISIONING_PROFILE_SPECIFIER=)

xcodebuild test -workspace xdrip.xcworkspace -scheme xdrip -destination "$SIMULATOR" \
  -parallel-testing-enabled NO "${SIGNING[@]}" -only-testing:xdripTests/LibreViewUploadTests
```

Leave out `-only-testing` for the full suite.
`CareLinkTests.testTimestampRepairPersistsSevenDayTotalsInSQLite` probably depends on the time
of day: it failed late on 2026-12-24, also without this work, and passed the next morning. Use
one simulator at a time: two at once overloaded a 16 GB Mac.

## Adding Libre 3

- It uses gateway `FSLibreLink3.Android` and needs `x-api-key` and `x-newyu-token` headers.
- History comes every 5 minutes. `Libre3RealtimeGlucoseReading.swift` already decodes it as
  `historicalLifeCount` and `historicalGlucoseMgDL`.
- The record number uses a 9-character serial and a shift of 19 bits. The transmitter has to
  pass the serial along.
- The sensor sends finished glucose values, so the formula question in step 3 goes away.
