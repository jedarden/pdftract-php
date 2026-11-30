#!/usr/bin/env bash
#
# The repo's definition of done: the PHPUnit suite, green.
#
#   scripts/definition-of-done.sh [--fast]
#
# --fast selects nothing today (the suite has no slow partition) and is
# consumed here rather than forwarded: PHPUnit rejects unknown options, so
# passing it through would fail the very quick gate it asks for. The suites
# gated on a serve-capable pdftract binary (groups serve-parity and
# real-server, env PDFTRACT_SERVE_BIN) skip with a message when it is unset,
# and the retired CLI-subprocess suites under tests/Retired/ are excluded
# from the default suite entirely — a plain green run needs no binary.
#
# On machines where php is not on PATH (the lab's nix store), the script
# falls back to the known php-with-extensions profile: plain `php` there
# lacks the curl extension the canonical client's tests need. composer gets
# the same treatment — a clean clone has no vendor/, and the composer install
# below needs a working composer even though PATH doesn't carry one. When the
# composer lookup fails on both PATH and the nix store (the profile has been
# garbage-collected from this box before, which left clean extractions with
# no way to provision vendor/ at all), a last-resort bootstrap downloads a
# checksum-pinned composer phar into a temp dir and runs it through the php
# already resolved above; CI's builder image carries composer and never
# reaches this path.
#
# When php is missing entirely — the lab's nix store has garbage-collected
# the php-with-extensions profile more than once — the script falls back to
# docker. The suite runs in the official php:8.2-cli image (repo mounted at
# /app, invoked as the calling uid:gid so no container artifacts are left
# root-owned). That image ships neither ext-zip nor unzip/7z, so a missing
# vendor/ is provisioned first with the composer:2 image (composer + zip
# tooling), reusing the host composer cache when one exists; the locked
# deps are pure PHP, so the vendor/ tree is portable between the two
# images. DOD_DOCKER=1 marks the suite re-exec so a container that somehow
# lacks php errors instead of recursing; boxes without docker keep the
# plain error, and CI's builder image (php on PATH) never reaches any of
# this.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

if ! command -v php >/dev/null 2>&1; then
    for candidate in /nix/store/*-php-with-extensions-*/bin/php; do
        if [[ -x "$candidate" ]]; then
            PATH="$(dirname "$candidate"):$PATH"
            export PATH
            break
        fi
    done
fi

if ! command -v php >/dev/null 2>&1; then
    if [[ "${DOD_DOCKER:-0}" == "1" ]]; then
        echo "error: php not found on PATH inside the docker fallback container" >&2
        exit 1
    fi
    if command -v docker >/dev/null 2>&1; then
        # The suite image cannot provision vendor/ itself: php:8.2-cli ships
        # neither ext-zip nor unzip/7z, so composer cannot extract dist
        # downloads in it. Provision with the composer image first (it
        # bundles composer plus zip tooling); the locked deps are pure PHP,
        # so the vendor/ tree is portable between the two images.
        if [[ ! -f vendor/autoload.php ]]; then
            COMPOSER_DOCKER_ARGS=(run --rm --user "$(id -u):$(id -g)")
            if [[ -d "$HOME/.cache/composer" ]]; then
                COMPOSER_DOCKER_ARGS+=(
                    -e COMPOSER_CACHE_DIR=/tmp/composer-cache
                    -v "$HOME/.cache/composer":/tmp/composer-cache
                )
            fi
            echo "==> vendor/ missing; provisioning it with the composer:2 image" \
                "(php:8.2-cli lacks the zip tooling composer needs to extract dists)" >&2
            docker "${COMPOSER_DOCKER_ARGS[@]}" \
                -v "$REPO_ROOT":/app -w /app \
                composer:2 install --no-interaction --no-progress || {
                echo "error: composer install via the composer:2 image failed; cannot provision vendor/" >&2
                exit 1
            }
        fi
        echo "==> php not found on PATH or in the nix store; running the suite inside docker php:8.2-cli" >&2
        exec docker run --rm \
            -e DOD_DOCKER=1 \
            --user "$(id -u):$(id -g)" \
            -v "$REPO_ROOT":/app -w /app \
            php:8.2-cli bash scripts/definition-of-done.sh "$@"
    fi
    echo "error: php not found on PATH (no nix php-with-extensions profile present, and docker is unavailable)" >&2
    exit 1
fi

# License gate — composer.json, the README, and the eventual Packagist
# listing all claim MIT, so assert the LICENSE file actually backs that
# claim before the suite runs: present at the repo root, opening with the
# standard MIT title, carrying a real "Copyright (c) <year> <holder>" line,
# verbatim standard grant text past the copyright, and a composer.json
# license field that agrees. composer validate does not check for the file,
# and a missing or divergent LICENSE is a silent blocker for the Packagist
# publication path (bf-64f).
mit_body='Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.'

license_gate() {
    if [[ ! -f LICENSE ]]; then
        echo "error: LICENSE missing at the repo root (composer.json declares MIT)" >&2
        return 1
    fi
    local declared
    declared="$(php -r 'echo json_decode(file_get_contents("composer.json"), true)["license"] ?? "";')"
    if [[ "$declared" != "MIT" ]]; then
        echo "error: composer.json license is '$declared'; LICENSE and the README claim MIT" >&2
        return 1
    fi
    if [[ "$(head -n 1 LICENSE)" != "MIT License" ]]; then
        echo "error: LICENSE does not open with the standard 'MIT License' title" >&2
        return 1
    fi
    if ! grep -qE '^Copyright \(c\) [0-9]{4,} .+' LICENSE; then
        echo "error: LICENSE copyright line missing or not 'Copyright (c) <year> <holder>'" >&2
        return 1
    fi
    if [[ "$(sed -n '/^Permission is hereby granted/,$p' LICENSE)" != "$mit_body" ]]; then
        echo "error: LICENSE grant body diverges from the standard MIT text" >&2
        return 1
    fi
    echo "==> license gate: LICENSE is the standard MIT text, consistent with composer.json (MIT)"
}

license_gate

if ! command -v composer >/dev/null 2>&1; then
    for candidate in /nix/store/*-composer-*/bin/composer; do
        if [[ -x "$candidate" ]]; then
            PATH="$(dirname "$candidate"):$PATH"
            export PATH
            break
        fi
    done
fi

# composer, third fallback: no PATH binary and no nix profile (e.g. after a
# nix store GC). Bootstrap a pinned phar rather than failing — a clean clone
# has no vendor/ to fall back on. Version and checksum are pinned to the
# release; https://getcomposer.org/download/2.11.3/composer.phar.sha256sum
# publishes the digest this pins.
COMPOSER=(composer)
if ! command -v composer >/dev/null 2>&1 && [[ ! -f vendor/autoload.php ]]; then
    PHAR_DIR="$(mktemp -d)"
    trap 'rm -rf "$PHAR_DIR"' EXIT
    echo "==> no composer on PATH or in the nix store; bootstrapping the pinned composer 2.11.3 phar"
    if ! curl -fsSL --max-time 120 -o "$PHAR_DIR/composer.phar" \
            https://getcomposer.org/download/2.11.3/composer.phar; then
        echo "error: composer phar download failed; cannot install vendor/" >&2
        exit 1
    fi
    echo "04f8b003da4e3a2459056591fbfebd02b4dc3e5adeb158616b90cf55a65113ec  $PHAR_DIR/composer.phar" \
        | sha256sum --check --status || {
        echo "error: composer phar checksum mismatch; refusing to run it" >&2
        exit 1
    }
    COMPOSER=(php "$PHAR_DIR/composer.phar")
fi

if [[ ! -f vendor/autoload.php ]]; then
    echo "==> vendor/ missing; running composer install"
    "${COMPOSER[@]}" install --no-interaction --no-progress
fi

ARGS=()
for arg in "$@"; do
    if [[ "$arg" == "--fast" ]]; then continue; fi
    ARGS+=("$arg")
done

exec php vendor/bin/phpunit "${ARGS[@]}"
