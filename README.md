<p align="center"><img src="docs/images/icon.png" width="128" alt="ShareDocs icon"></p>

<h1 align="center">ShareDocs</h1>

<p align="center">Send files to other Macs in your local network.<br>Like AirDrop, but the Macs may be in different rooms, on different floors, on Wi-Fi or on cable.</p>

<p align="center"><b><a href="https://github.com/AlekseiMakhov/ShareDocs/releases/latest">Download for macOS</a></b></p>

<p align="center"><img src="docs/images/transfer.png" width="708" alt="Two panels: a request to accept files from Anna, and the same files being downloaded"></p>

ShareDocs lives in the menu bar. There is no cloud, no server and no account: files go straight from one Mac to the other.

## How it works

1. **Send.** Right-click a file or a folder in Finder and choose *Send to ShareDocs*, drop it on the menu bar icon, or click a person in the panel.
2. **Accept.** The other person sees who sends what, and accepts or declines. Nothing is transferred before that.
3. **Done.** The files are downloaded to `~/ShareDocs/<sender>`. You keep the original, and no second copy is made on your Mac.

<p align="center"><img src="docs/images/finder-menu.png" width="330" alt="Send to ShareDocs in the menu of a file in Finder"></p>

If the other Mac is off, the request waits until it is back. If the connection breaks in the middle of a large file, the download goes on from the same byte, even after a restart of the app.

## Install

1. Download the disk image from the [latest release](https://github.com/AlekseiMakhov/ShareDocs/releases/latest). It is signed and notarized by Apple.
2. Open it and double-click ShareDocs. It offers to move itself to Applications and opens from there right away. An older version is updated the same way; people and settings stay.

Dragging the app to Applications works too, but then you have to open it yourself.

## First start

<p align="center"><img src="docs/images/first-start.png" width="708" alt="The welcome panel with four steps, and a six-digit code to compare"></p>

1. Open ShareDocs on both Macs, say what others should call you, and follow the welcome panel. The local network permission is the one it cannot work without.
2. Click *Add Person* and choose the other Mac from the list. If it is not there, type its address: each Mac shows its own.
3. Compare the six digits on both screens and confirm. This is needed once per Mac.

To change your name later, click it at the top of the panel: people who already know you will see the new one. To call someone otherwise on your Mac only, right-click them and choose *Rename…*. The folder with their files is renamed too.

Guest Wi-Fi networks often keep devices apart from each other. ShareDocs cannot help there, not even with an address.

## Security

- Connections are encrypted with TLS 1.3. Each Mac has its own key, kept in the keychain, and accepts only the keys of people it has met.
- The six-digit code is made of both keys and random numbers from both sides, so someone in the middle would make the two codes differ.
- Every file is checked by its SHA-256. Received files carry the quarantine mark, so macOS checks a program before its first start.
- A list of files from another Mac is checked before use: no path or link in it can lead outside the folder for received files.

The code has not been audited by anyone else.

## Requirements

macOS 14 or later, Apple silicon or Intel. So far it has been tried on macOS 26 only.

## Build it yourself

You need Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen). To sign with your own certificate, put your team ID in place of `6S43T3N4UL` in `project.yml`.

```sh
make install
```

| Command | What it does |
|---|---|
| `make build` | Debug build, a separate app called *ShareDocs Debug* |
| `make run` | Builds and opens it |
| `make test` | Tests of the `ShareKit` package |
| `make test-bonjour` | Looks for a second node in the real local network |
| `make check` | Build, tests and code style |
| `make install` | Release build into `/Applications` |
| `make dmg` | Disk image signed with Developer ID |
| `make notarize` | Sends the image to Apple and attaches the ticket |
| `make release` | `check`, `dmg` and `notarize` |

Notarization needs access to Apple's notary service, saved once under the name `sharedocs`. The command asks for an Apple ID and an [app-specific password](https://support.apple.com/102654):

```sh
xcrun notarytool store-credentials sharedocs --team-id 6S43T3N4UL
```

## Inside

- `Apps/ShareDocs`: the menu bar icon, the panel, the Finder service, notifications.
- `Apps/FinderExtension`: the item in Finder's menu. Sandboxed; it only passes the chosen paths to the app.
- `Packages/ShareKit`: everything else. `ShareCore` holds the protocol and the rules for paths, `ShareNet` the keys, connections and discovery, `ShareTransfer` the people, the queue and the files.

The plan and the design notes are in Russian: [docs/plan.md](docs/plan.md), [docs/design.md](docs/design.md).

## License

[MIT](LICENSE)
