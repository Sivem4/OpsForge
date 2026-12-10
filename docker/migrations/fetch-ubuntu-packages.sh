#!/bin/sh
set -eu

manifest=$1
destination=$2
mkdir "$destination"

while read -r checksum path extra || [ -n "$checksum" ]; do
    case "$checksum" in ''|\#*) continue ;; esac
    case "$path" in
        pool/*_amd64.deb|pool/*_all.deb) ;;
        *) printf 'Invalid package path in %s: %s\n' "$manifest" "$path" >&2; exit 1 ;;
    esac
    if [ -n "$extra" ] || [ "${#checksum}" -ne 64 ]; then
        printf 'Invalid checksum entry for %s\n' "$path" >&2
        exit 1
    fi
    case "$checksum" in
        *[!0-9a-f]*) printf 'Invalid SHA-256 for %s\n' "$path" >&2; exit 1 ;;
    esac

    package=$destination/${path##*/}
    if [ -e "$package" ]; then
        printf 'Duplicate package filename in %s: %s\n' "$manifest" "${path##*/}" >&2
        exit 1
    fi
    partial=$package.part
    for source in \
        'https://archive.ubuntu.com/ubuntu' \
        'https://security.ubuntu.com/ubuntu' \
        'https://snapshot.ubuntu.com/ubuntu/20261210T000000Z'; do
        if curl --fail --silent --show-error --location \
            --proto '=https' --proto-redir '=https' \
            --connect-timeout 6 --max-time 20 --retry 1 --retry-delay 1 --retry-max-time 15 \
            --output "$partial" "$source/$path"; then
            if printf '%s  %s\n' "$checksum" "$partial" | sha256sum --check --status; then
                mv "$partial" "$package"
                printf 'Verified %s from %s\n' "${path##*/}" "$source"
                break
            fi
            printf 'SHA-256 mismatch for %s at %s\n' "$path" "$source" >&2
        else
            printf 'Download failed for %s at %s\n' "$path" "$source" >&2
        fi
        rm -f "$partial"
    done
    if [ ! -f "$package" ]; then
        printf 'No source supplied the locked bytes for %s\n' "$path" >&2
        exit 1
    fi
done < "$manifest"
