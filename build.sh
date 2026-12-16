#!/bin/bash
# 拾影 · 一键构建脚本（命令行构建，不依赖 DevEco Studio 图形界面）
# 用法：./build.sh          构建未签名 HAP
#      ./build.sh --sign   借用本机已有调试签名材料，产出可直接真机安装的 HAP
#                          （会临时把 bundleName 改为 com.zmc.ittoolbox，仅用于自测）
set -e

DEVECO="${DEVECO_HOME:-/Volumes/SSD/Applications/DevEco-Studio.app}"
PROJ="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$PROJ"

DEBUG_BUNDLE="com.zmc.ittoolbox"
DEBUG_DIR="/Users/zhangmengchun/.ohos/config"
DEBUG_CERT="$DEBUG_DIR/default_ITToolbox_GqzzOT6AI03hKGCRHbTn5BP3BJfBecHCO5wVlC7w=.cer"
DEBUG_PROFILE="$DEBUG_DIR/default_ITToolbox_GqzzOT6AI03hKGCRHbTn5BP3BJfBecHCO5wVlC7w=.p7b"
DEBUG_P12="$DEBUG_DIR/default_ITToolbox_GqzzOT6AI03hKGCRHbTn5BP3BJfBecHCO5wVlC7w=.p12"
DEBUG_PWD="0000001b6520e68dbfafd2af52afe71b5f77f885ac796a25653dfb373186da4073881952776b195f07aef3"

export DEVECO_SDK_HOME="$DEVECO/Contents/sdk"
export NODE_HOME="$DEVECO/Contents/tools/node"
export JAVA_HOME="$DEVECO/Contents/jbr/Contents/Home"
export PATH="$NODE_HOME/bin:$JAVA_HOME/bin:$PATH"

if [ "$1" == "--sign" ]; then
  if [ ! -f "$DEBUG_PROFILE" ]; then
    echo "未找到本机调试签名材料：$DEBUG_PROFILE"
    exit 1
  fi
  echo "==> 临时应用调试签名（bundleName -> $DEBUG_BUNDLE）"
  node - "$PROJ" "$DEBUG_CERT" "$DEBUG_PROFILE" "$DEBUG_P12" "$DEBUG_PWD" "$DEBUG_BUNDLE" <<'EOF'
const fs = require('fs');
const [proj, cert, profile, p12, pwd, bundle] = process.argv.slice(2);
let app = fs.readFileSync(proj + '/AppScope/app.json5', 'utf8');
app = app.replace(/com\.zmc\.[a-zA-Z0-9_.]+/, bundle);
fs.writeFileSync(proj + '/AppScope/app.json5', app);
let bp = fs.readFileSync(proj + '/build-profile.json5', 'utf8');
const sig = `"signingConfigs": [
    {
      "name": "default",
      "type": "HarmonyOS",
      "material": {
        "certpath": "${cert}",
        "keyAlias": "debugKey",
        "keyPassword": "${pwd}",
        "profile": "${profile}",
        "signAlg": "SHA256withECDSA",
        "storeFile": "${p12}",
        "storePassword": "${pwd}"
      }
    }
  ],`;
bp = bp.replace('"signingConfigs": [],', sig);
bp = bp.replace('"name": "default",\n        "compatibleSdkVersion"', '"name": "default",\n        "signingConfig": "default",\n        "compatibleSdkVersion"');
fs.writeFileSync(proj + '/build-profile.json5', bp);
console.log('signing patched');
EOF
fi

cd "$BUILD_DIR"
echo "==> 构建 HAP"
node "$DEVECO/Contents/tools/hvigor/bin/hvigorw.js" \
  --mode module -p module=entry@default -p product=default assembleHap --no-daemon

mkdir -p "$PROJ/build-outputs"
cp entry/build/default/outputs/default/*.hap "$PROJ/build-outputs/" 2>/dev/null || true
echo "==> 完成，产物在 build-outputs/"
ls -lh "$PROJ/build-outputs/" | tail -3
