"""GHDL araçlarının yerini bulur; GHDL kullanan Python betikleri bunu paylaşır.

Arama sırası, ilk bulunan kullanılır:
  1. ortam değişkeni GHDL (ghwdump için GHWDUMP): çalıştırılabilir dosyanın tam yolu
  2. <depo>/.tools/ghdl-6.0.0/bin/ (taşınabilir yerel kopya, Git'te değil)
  3. yalnız ghwdump için: bulunan ghdl ile aynı klasör
  4. PATH
Bulunamazsa açıklayıcı bir mesajla çıkış kodu 1 döner. PATH değiştirilmez.
"""
import os, pathlib, shutil, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
LOCAL_BIN = ROOT / ".tools/ghdl-6.0.0/bin"


def _search(name, variable, folders=()):
    value = os.environ.get(variable)
    if value:
        if pathlib.Path(value).is_file():
            return pathlib.Path(value)
        sys.exit(f"{variable} is set but is not a file: {value}")
    for folder in (LOCAL_BIN, *folders):
        for file in (folder / f"{name}.exe", folder / name):
            if file.is_file():
                return file
    found = shutil.which(name)
    return pathlib.Path(found) if found else None


def _require(path, name, variable):
    if path is None:
        sys.exit(f"{name} not found. Set {variable} to the executable, put {name} on PATH "
                 f"or place GHDL 6.0.0 in .tools/ghdl-6.0.0/bin/.")
    return path


def find_ghdl():
    return _require(_search("ghdl", "GHDL"), "ghdl", "GHDL")


def find_ghwdump():
    ghdl = _search("ghdl", "GHDL")
    return _require(_search("ghwdump", "GHWDUMP", (ghdl.parent,) if ghdl else ()), "ghwdump", "GHWDUMP")
