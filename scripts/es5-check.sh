#!/bin/zsh
# Verify the tablet client parses as ES5 (iOS 9 Safari) and ships no purple.
set -euo pipefail
cd "${0:A:h}/.."
echo "==> acorn --ecma5 Resources/client/app.js"
npx --yes acorn@8.14.0 --ecma5 --silent Resources/client/app.js
# Belt and braces: grep for ES2015+ API usage acorn can't see (it parses, doesn't type-check).
if grep -nE '\bfetch\(|=>|`|\b(let|const|class)\s|Promise|\.includes\(|Object\.assign|\.startsWith\(|\.endsWith\(|\.find\(|Array\.from' Resources/client/app.js; then
  echo "ES2015+ construct found above" >&2; exit 1
fi
echo "==> CSS: no grid, no custom properties"
if grep -nE 'display:\s*grid|var\(--|--[a-z-]+:' Resources/client/style.css Resources/client/orion.css; then echo "Forbidden CSS above" >&2; exit 1; fi
scripts/no-purple.sh
echo "ES5 check passed"
