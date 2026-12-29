#!/bin/zsh
# Compila BlockPixel y arma dist/BlockPixel.app. Uso: scripts/build_app.sh [release|debug]
set -e
root="${0:A:h:h}"
config="${1:-release}"
app="${BLOCKPIXEL_APP:-$root/dist/BlockPixel.app}"
cd "$root"
swift build -c "$config"
binary="$(swift build -c "$config" --show-bin-path)/BlockPixel"

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# Archivo nuevo en lugar de pisar el anterior: así recompilar no cierra una copia que esté abierta.
cp "$binary" "$app/Contents/MacOS/BlockPixel.new"
# Los símbolos de depuración llevan la ruta de las fuentes en esta Mac: no van en la app que se entrega.
[ "$config" = release ] && strip -S "$app/Contents/MacOS/BlockPixel.new"
mv -f "$app/Contents/MacOS/BlockPixel.new" "$app/Contents/MacOS/BlockPixel"
cp scripts/Info.plist "$app/Contents/Info.plist"
rsync -a --delete Resources/lang "$app/Contents/Resources/"
[ -f Resources/BlockPixel.icns ] && cp Resources/BlockPixel.icns "$app/Contents/Resources/"
[ -f Resources/bbmodel.icns ] && cp Resources/bbmodel.icns "$app/Contents/Resources/"
codesign --force --sign - "$app" 2>/dev/null
echo "Listo: $app"
