# Brave Duo: bundled uBlock Origin resources

Builds `Sources/Brave/Frontend/Browser/Duo/Resources/ubo-resources.json` and `ubo-scriptlets.json`
the way Brave's component packager (brave/brave-core-crx-packager) does, from the brave/uBlock
commit it pins. The app rebuilds the scriptlets itself at runtime (`DuoUBlockScriptlets.swift`);
these bundled copies are the offline fallback.

    git clone https://github.com/brave/uBlock uBlock   # check out the commit the packager pins
    npm install
    node generate.mjs uBlock ../../Sources/Brave/Frontend/Browser/Duo/Resources
