#!/bin/bash
set -e
cd -P "$(dirname "${BASH_SOURCE[0]}")"

if [[ -L .venv ]]; then
  echo "Cannot clear .venv because it is a symbolic link." >&2
  exit 1
fi

echo "Making sure you have the latest version of uv.."
uv self update || echo "Continuing with the installed version of uv." >&2

echo "Recreating .venv and installing dependencies.."
export UV_PROJECT_ENVIRONMENT="$PWD/.venv"
uv venv --clear .venv
uv sync

echo "Installing Jupyter kernel spec for $UV_PROJECT_ENVIRONMENT.."
uv run python -m ipykernel install --user --env VIRTUAL_ENV "$UV_PROJECT_ENVIRONMENT" --name=undercover --display-name "Undercover"
echo "Use the 'undercover' kernel in Jupyter notebooks."
echo
echo "To launch Jupyter Lab in the uv environment:"
echo " uv run --with jupyter jupyter lab"
echo
echo "To launch nvim in the uv environment (for molten.nvim):"
echo " uv run nvim"

echo "Installing Node dependencies and Playwright.."
# Playwright 1.63 omits Ventura from its downloads, but its macOS 14 build runs on 13.
if [[ $OSTYPE == darwin* && $(sw_vers -productVersion) == 13.* ]]; then
  platform=mac14
  if [[ $(uname -m) == arm64 ]]; then
    platform=mac14-arm64
  fi
  PLAYWRIGHT_HOST_PLATFORM_OVERRIDE="$platform" npm install
else
  npm install
fi
