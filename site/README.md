# Download page

Static page served at the download domain (placeholder `mamo.app`). `/get?code=XXXXXX` shows the
family's pairing code and an "Open Family IT and connect" link (`mamo://pair?code=…`). The download
button reads `/appcast.json`, the same feed the app checks for updates.

Deploy: `vercel deploy site --prod` (or any static host), then upload the DMG and `appcast.json`
produced by `Scripts/release.sh`. `Referrer-Policy: no-referrer` keeps the code out of third-party logs.
