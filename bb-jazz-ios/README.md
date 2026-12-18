# B♭ for iPhone

The YouTube Music source for the B♭ board. The board's website (on a Chromebook, PC, etc.)
asks this phone over the hotspot for search and up-next results; the app fetches them from
YouTube Music and sends them back. The app's screen only shows whether the server is up and
how much data it has moved. Keep it open while using the board.

## Build the app on GitHub

1. Create a new repository on github.com, e.g. `BbJazz`.
2. Choose **Add file → Upload files**. Drag in everything in this folder: `App`, `Web`, `.github`,
   `project.yml` and `README.md`. Then commit.
3. Open the **Actions** tab. The "Build IPA" run starts by itself and takes about 2 minutes.
   - If Actions shows no workflow, the `.github` folder didn't upload. Fix it with
     **Add file → Create new file**: name it `.github/workflows/build.yml` and paste in the
     contents of that file from this folder.
4. Open the finished run. Under **Artifacts**, download **BbJazz**. It's a zip; inside is `BbJazz.ipa`.

## Put it on the iPhone

Sign and install `BbJazz.ipa` with your Apple developer account, using your usual sideloader
(iloader, Sideloadly or AltStore). With a paid developer account, the app keeps working for a year.

On the iPhone, the first time:

- **Settings → Privacy & Security → Developer Mode** → on. The phone restarts.
- If the app says "Untrusted Developer": **Settings → General → VPN & Device Management** → trust your account.

## Notes

- The first time it opens, allow B♭ to find devices on your local network, or the board can't reach it.
- iOS pauses apps in the background, so keep B♭ open. It keeps the screen on.
