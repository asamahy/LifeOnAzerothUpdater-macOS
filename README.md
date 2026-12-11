# Life on Azeroth Updater (macOS)

>Disclaimer: parsing logic and code was done using Claude and other chatbots.

A menu bar app that keeps the **Life on Azeroth: Market** addon's auction house prices up to date. A single zsh script, wrapped into a native app with [Platypus](https://sveinbjorn.org/platypus).

<div align="center"><img src="screenshots/Screenshot-1.png" alt="Description"></div>

It downloads the latest `Data.lua` for your region and ruleset into  
`<game folder>/_forever_/Interface/AddOns/LifeOnAzeroth_Data/`.  
Type `/reload` in game afterwards.

## Requirements

- Tested on macOS Sequoia (15.x).
- [Platypus](https://sveinbjorn.org/platypus) 5.x with its command line tool (`platypus -v`)
  > you can enable the command line tool from Platypus's settings.
- The **Life on Azeroth: Market** addon installed. ([CurseForge](https://www.curseforge.com/wow/addons/lifeonazeroth-market))

------

## How to get it

A premade app bundle can be downloaded from [releases](https://github.com/asamahy/LifeOnAzerothUpdater-macOS/releases)

-----

## Build

First clear quarantine since anything later will inherit the block.
```
xattr -cr *
```
Now to Build the platypus app:
```
curl -LO https://raw.githubusercontent.com/sanredz/LifeOnAzeroth-Addon/refs/heads/main/companion/app.ico

platypus -y -a 'Life on Azeroth Updater' -o 'Status Menu' -p /bin/zsh \
  -i app.icns -I com.lifeonazeroth.updater -V 1.0.0 \
  -B -c -K Icon -L app.icns -D -T 'public.folder' \
  LifeOnAzerothPrices.sh '/Applications/Life on Azeroth Updater.app'
```
-----

>Optional: make the app start the script at launch. 

Normally, Platypus only runs the script on a menu click, so without this the app will never essentially start until
you click on the menu bar icon.

```
cd '/Applications/Life on Azeroth Updater.app/Contents/MacOS' \
  && mv 'Life on Azeroth Updater' ScriptExec \
  && cat > 'Life on Azeroth Updater' <<'EOF'
#!/bin/zsh
d=${0:A:h}
/bin/zsh "$d/../Resources/script" --start </dev/null >/dev/null 2>&1 &!
exec "$d/ScriptExec" "$@"
EOF
chmod +x 'Life on Azeroth Updater'
```
-------

## Use

- choose Region and Ruleset (both auto-detected from the game; picking one overrides it)
- choose the Game folder (auto-detected, or pick the directory that contains `_forever_`)
- you can set the Check interval (30 min, 1 hour, 2 hours)
- you can also Check now, Pause / Resume, 
- set Notifications (all, errors only, off). 
- Only check while WoW is running.
- Start at login
- open the game folder or the log, check for a script update. 
- Uninstall application.

------

##### Note:
Checks run in the background at the chosen interval (plus up to 3 minutes of jitter), when WoW starts, and after the Mac wakes. A missing `Data.lua` is always fetched, even when WoW is not running. Offline checks are skipped quietly and retried after 5 minutes.

## Saved Files

| File | Location  |
| --- | --- |
| Saved settings | `~/Library/Application Support/LifeOnAzeroth/prices.ini` |
| Log (trimmed at 200 KB) | `~/Library/Logs/LifeOnAzeroth/prices.log` |
| Launchd agent | `~/Library/LaunchAgents/com.lifeonazeroth.prices.plist` |

-----

## Command line
You can also run the script itself without the menu bar app.
```
zsh LifeOnAzerothPrices.sh --once      # force an update and print the result
zsh LifeOnAzerothPrices.sh --wow '/Applications/World of Warcraft' --region eu --ruleset PvP
zsh LifeOnAzerothPrices.sh --uninstall
```

`--ruleset` takes a name (`PvP`, `Normal`, `Roleplay`, `Roleplay PvP`) or `0`-`3`. Other flags: `--loop` (run the updater in the foreground), `--start` (start it in the background).

Uninstall removes the settings, log, login item and the app (to the Trash). The prices already installed in the game stay.

------