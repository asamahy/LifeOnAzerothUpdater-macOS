#!/usr/bin/env bash

SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)";
INSTALL_LOCATION='/Applications/Life on Azeroth Updater.app'

# download icon
curl -LOs https://raw.githubusercontent.com/sanredz/LifeOnAzeroth-Addon/refs/heads/main/companion/app.ico
# convert icon the use it otherwise continue without it and use text.
if [ -f 'app.ico' ]; then
    echo icon found and using it for menu and app icon.
    echo
    sips -s format icns -z 256 256 app.ico --out app.icns 1>/dev/null 2>&1
    platypus -y -a 'Life on Azeroth Updater' -o 'Status Menu' -p /bin/zsh \
    -i app.icns -I com.lifeonazeroth.updater -V 1.0.0 \
     -B -c -K Icon -L app.icns -D -T 'public.folder' \
    LifeOnAzerothPrices.sh "${INSTALL_LOCATION}"
else
    echo "no icon found, defaulting to Text"
    echo your menu icon will be the string LoA.
    echo
    platypus -y -a 'Life on Azeroth Prices' -o 'Status Menu' -p /bin/zsh \
    -i app.icns -I com.lifeonazeroth.prices -V 1.0.0 \
    -B -c -K Text -Y 'LoA' -D -T 'public.folder' \
    LifeOnAzerothPrices.sh '/Applications/Life on Azeroth Prices.app'
fi

# patch the run to make the app start the script at launch. 
if [ -f "${INSTALL_LOCATION}/Contents/MacOS/Life on Azeroth Updater" ]; then
    echo patching app run script launch
    echo
    cd "${INSTALL_LOCATION}/Contents/MacOS" \
    && mv 'Life on Azeroth Updater' ScriptExec \
    && cat > 'Life on Azeroth Updater' <<'EOF'
#!/bin/zsh
d=${0:A:h}
/bin/zsh "$d/../Resources/script" --start </dev/null >/dev/null 2>&1 &!
exec "$d/ScriptExec" "$@"
EOF
    echo Setting permissions
    chmod +x 'Life on Azeroth Updater'
    else
        echo "something went wrong and the app wasn't created."
        echo
fi

# cleanup
rm "$SCRIPT_DIR"/app.ico "$SCRIPT_DIR"/app.icns