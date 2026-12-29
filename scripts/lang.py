#!/usr/bin/env python3
"""Revisa las traducciones de los textos propios de BlockPixel.

Cada texto se escribe en el código en español e inglés: tr("Cortar", "Cut"). Los demás idiomas están en
Resources/lang/blockpixel_<idioma>.json, con el inglés como clave. Los valores intercalados son %0, %1…

    scripts/lang.py            actualiza blockpixel_en.json (la lista de textos) y dice qué falta en cada idioma
    scripts/lang.py --check    solo revisa; termina con error si falta o sobra algo
    scripts/lang.py --prune    además quita de cada idioma los textos que ya no se usan
"""
import glob, json, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LANG = os.path.join(ROOT, "Resources", "lang")


def literal(source, i):
    """Lee el literal de Swift que empieza en i. Devuelve la plantilla con %0, %1… y dónde termina."""
    i, out, values = i + 1, "", 0
    while source[i] != '"':
        if source[i] != "\\":
            out += source[i]
            i += 1
        elif source[i + 1] == "(":
            depth, i = 1, i + 2
            while depth:
                if source[i] == '"':
                    i = literal(source, i)[1]
                    continue
                depth += (source[i] == "(") - (source[i] == ")")
                i += 1
            out += f"%{values}"
            values += 1
        elif source[i + 1] == "u":
            end = source.index("}", i)
            out += chr(int(source[i + 3:end], 16))
            i = end + 1
        else:
            out += {"n": "\n", "t": "\t"}.get(source[i + 1], source[i + 1])
            i += 2
    return out, i + 1


def texts():
    """Inglés → (español, archivo) de cada par del código: tr("…", "…") y los títulos ("…", "…")."""
    found = {}
    for path in sorted(glob.glob(os.path.join(ROOT, "Sources", "BlockPixel", "**", "*.swift"), recursive=True)):
        name = os.path.basename(path)[:-6]
        if "Test" in name:
            continue
        source = open(path, encoding="utf-8").read()
        for match in re.finditer(r'(?<![\w.])tr\(\s*(?=")|(?<![\w])\((?=")', source):
            spanish, end = literal(source, match.end())
            comma = re.match(r'\s*,\s*(?=")', source[end:])
            if not comma:
                continue
            english, end = literal(source, end + comma.end())
            # Un título suelto es un par exacto; otras tuplas, como las de atributos de un archivo, no se traducen.
            if not match.group().startswith("tr"):
                line = source[source.rfind("\n", 0, match.start()) + 1:match.start()]
                if source[end] != ")" or not re.search(r'(title: |return |, |\? )$', line) or re.search(r'return $', line) and "case ." not in line:
                    continue
                if len(english) < 2:
                    continue
                if name in ("Language", "ModelOps", "FBXExport", "ColladaExport", "OBJExport", "GLTFExport"):
                    continue
            # Fuera los nombres de símbolos y lo que no tiene letras.
            if re.search(r"[^\W\d_]", re.sub(r"%\d", "", english)) and not re.fullmatch(r"[a-z0-9]*(\.[a-z0-9]+)+", english):
                found.setdefault(english, (spanish, name))
    return found


def holes(text):
    return sorted(re.findall(r"%\d", text))


def main():
    check, prune = "--check" in sys.argv, "--prune" in sys.argv
    found, problems = texts(), 0
    listing = os.path.join(LANG, "blockpixel_en.json")
    wanted = {key: key for key in sorted(found)}
    current = json.load(open(listing, encoding="utf-8")) if os.path.exists(listing) else {}
    if current != wanted:
        if check:
            problems += 1
            print("blockpixel_en.json no está al día: corre scripts/lang.py")
        else:
            write(listing, wanted)
    print(f"{len(found)} textos")
    for path in sorted(glob.glob(os.path.join(LANG, "*.json"))):
        language = os.path.basename(path)[:-5]
        if language.startswith("blockpixel_") or language in ("en", "es"):
            continue
        own = os.path.join(LANG, f"blockpixel_{language}.json")
        have = json.load(open(own, encoding="utf-8")) if os.path.exists(own) else {}
        missing = [key for key in found if not have.get(key, "").strip()]
        # Las claves con punto, como action.move_up, corrigen una traducción heredada de Blockbench.
        unused = [key for key in have if key not in found and not re.fullmatch(r"[\w+-]+(\.[\w+-]+)+", key)]
        wrong = [key for key in found if key in have and holes(have[key]) != holes(key)]
        problems += len(missing) + len(unused) + len(wrong)
        if missing or unused or wrong:
            print(f"{language}: faltan {len(missing)}, sobran {len(unused)}, con valores mal puestos {len(wrong)}")
            for title, keys in (("falta", missing), ("sobra", unused), ("mal", wrong)):
                for key in keys[:8]:
                    print(f"    {title}: {key!r}")
        if prune and unused:
            write(own, {key: value for key, value in have.items() if key not in unused})
    print("completo" if not problems else f"{problems} por resolver")
    return 1 if check and problems else 0


def write(path, values):
    with open(path, "w", encoding="utf-8") as file:
        json.dump(values, file, ensure_ascii=False, indent="\t")
        file.write("\n")


if __name__ == "__main__":
    sys.exit(main())
