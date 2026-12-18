# B♭ for iPhone

A YouTube Music jazz player. Search any song (e.g. "moanin mingus big band"). Tap one, and
similar jazz lines up after it. Songs play through YouTube's own player, inside the app.
Nothing plays until you tap a song, and the screen stays awake while music is playing.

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

- Music comes out of the iPhone, or whatever it's connected to (Bluetooth, AirPlay, AUX).
- Keep the app open while listening. YouTube's player stops when the app is in the background
  or the phone is locked.
- A few songs don't allow playback outside YouTube. The app says so and skips to the next one.
