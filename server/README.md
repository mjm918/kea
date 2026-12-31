# kea-sync

The server Kea's Macs sync through. It is small, written in Swift, and it cannot read what it keeps.

## What it sees

- Locked records with random-looking names. The key never leaves your Macs.
- How many records a group has, how big they are, and when they change.
- The address a request comes from, in memory only, to stop floods. Nothing about requests is written down.

There are no accounts, names, mail addresses or passwords. A group is known by its public key, and every request is
signed with it, so only the Macs of a group can read, change or erase its records.

## Shared Nests

A Nest shared from Kea by link is kept here too, locked with a key that is only in the link: the part after the `#`,
which browsers never send. `/n/…` is the page that opens the lock and shows the Nest, in any browser. It loads nothing
from anywhere else, except the live pages somebody put into that Nest.

- Anyone with the link can read the Nest. Only its owner, and the people the owner said yes to in Kea, can write to it.
- While a Nest is open, who is there and where they point is passed on, locked, and never kept.
- When the owner stops sharing, the server erases it. Only its number stays, so the link cannot be used again.

## Run your own

With Docker, on any machine:

```sh
docker build -t kea-sync .
docker run -d -p 8080:8080 -v kea_sync:/data kea-sync
```

Put it behind something that speaks HTTPS. In Kea open Settings › Sync, then "Use your own server", and fill in its address.
Use the same address on every Mac.

On [Fly](https://fly.io), change `app` in `fly.toml` to a name of your own, then:

```sh
fly apps create your-name
fly volumes create kea_sync_data --region sjc --size 1
fly deploy --ha=false
```

Keep it at one machine: all data is in one SQLite file on its disk.

## Settings

| Name | Usual value | What it does |
| --- | --- | --- |
| `KEA_SYNC_DATA` | `/data/kea-sync.sqlite` in the container | Where the data is |
| `KEA_SYNC_HOST`, `PORT` | `0.0.0.0`, `8080` in the container | Where it listens |
| `KEA_SYNC_LIMIT_MB` | 50 | Room for each group |
| `KEA_SYNC_TOTAL_MB` | 800 | Room for all groups together |
| `KEA_SYNC_NEW_PER_DAY` | 10 | New groups from one address in a day |
| `KEA_SYNC_GROW_MB_PER_DAY` | 150 | How much the groups of one address may grow in a day |
| `KEA_NEST_LIMIT_MB` | 25 | Room for one shared Nest, pictures and all |
| `KEA_NEST_TOTAL_MB` | 120 | Room for all shared Nests together. With the total of the groups it has to fit on the disk |
| `KEA_NEST_GROW_MB_PER_DAY` | 40 | How much shared Nests from one address may grow in a day |
| `KEA_SYNC_PLACE` | the machine's id on Fly.io, else none | Any word. Change it when you put back an older copy of the data: the Macs then send what the copy does not have. |
| `KEA_SYNC_ADDRESS_HEADER` | none | The header your proxy puts the caller's address in. Set it only behind a proxy that always writes it. |

## Work on it

```sh
swift build
swift test
KEA_SYNC_DATA=/tmp/kea-sync.sqlite KEA_SYNC_HOST=127.0.0.1 PORT=8091 .build/debug/kea-sync
```

The rules both sides follow are in `Sources/KeaCore/Sync` of the app. Its tests also run against a real server:

```sh
KEA_SYNC_TEST_SERVER=http://127.0.0.1:8091 swift test --filter SyncLive
```
