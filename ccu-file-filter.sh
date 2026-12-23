#!/usr/bin/env bash

ccu_is_excluded_path() {
    case "/$1/" in
        */.git/*|*/node_modules/*|*/vendor/*|*/dist/*|*/build/*|*/target/*|\
        */__pycache__/*|*/.next/*|*/.nuxt/*|*/.svelte-kit/*|*/.cache/*|\
        */.turbo/*|*/coverage/*|*/.tox/*|*/.mypy_cache/*|*/.pytest_cache/*|\
        */.venv/*|*/venv/*|*/.eggs/*|*/Pods/*|*/.gradle/*|*/.idea/*|\
        */.terraform/*|*/bower_components/*)
            return 0
            ;;
    esac

    case "${1##*.}" in
        png|PNG|jpg|JPG|jpeg|JPEG|gif|GIF|webp|WEBP|ico|ICO|icns|ICNS|\
        woff|WOFF|woff2|WOFF2|ttf|TTF|otf|OTF|eot|EOT|\
        mp3|MP3|mp4|MP4|wav|WAV|avi|AVI|mov|MOV|mkv|MKV|flac|FLAC|ogg|OGG|\
        zip|ZIP|tar|TAR|gz|GZ|bz2|BZ2|7z|7Z|rar|RAR|xz|XZ|\
        pdf|PDF|doc|DOC|docx|DOCX|xls|XLS|xlsx|XLSX|ppt|PPT|pptx|PPTX|\
        exe|EXE|dll|DLL|so|SO|dylib|DYLIB|o|O|a|A|pyc|PYC|pyo|PYO|\
        class|CLASS|wasm|WASM|map|MAP|db|DB|sqlite|SQLITE|sqlite3|SQLITE3|\
        psd|PSD|ai|AI|sketch|SKETCH)
            return 0
            ;;
    esac
    return 1
}

ccu_is_binary_file() {
    local path="$1"
    local mime
    if command -v file >/dev/null 2>&1; then
        if [ "$(uname -s)" = "Darwin" ]; then
            mime="$(file -bI "$path" 2>/dev/null || true)"
            case "$mime" in
                *"charset=binary"*) return 0 ;;
            esac
        else
            mime="$(file -b --mime-encoding "$path" 2>/dev/null || true)"
            case "$mime" in
                binary) return 0 ;;
            esac
        fi
        return 1
    fi

    [ -s "$path" ] && ! LC_ALL=C grep -Iq . "$path"
}
