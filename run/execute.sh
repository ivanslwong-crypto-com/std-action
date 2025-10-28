#!/usr/bin/env bash

set -e
set -o pipefail

echo "🔍 Debug: === System Info ==="
nix --version
echo ""

echo "🔍 Debug: === Initial Variables ==="
#shellcheck disable=SC2154
echo "🔍 Debug: DRV_IMPORT_FROM_DISCOVERY=$DRV_IMPORT_FROM_DISCOVERY"
echo "🔍 Debug: EVALSTORE_IMPORT=$EVALSTORE_IMPORT"
echo "🔍 Debug: actionDrv=$actionDrv"
echo "🔍 Debug: cell=$cell"
echo "🔍 Debug: block=$block"
echo "🔍 Debug: target=$target"
echo "🔍 Debug: action=$action"
echo "🔍 Debug: REMOTE_STORE=$REMOTE_STORE"
echo ""

#shellcheck disable=SC2154
if [[ "$DRV_IMPORT_FROM_DISCOVERY" == "false" ]]; then
   echo "🔍 Debug: Importing from local EVALSTORE_IMPORT"
   unzstd < "$EVALSTORE_IMPORT/$(basename "$actionDrv").zst" | nix-store --import &>/dev/null
else
   echo "🔍 Debug: Importing from discovery via SSH"
   ssh discovery -- "nix-store --query --requisites $actionDrv | nix-store --stdin --export | zstd" \
   | unzstd | nix-store --import &>/dev/null
fi
echo "🔍 Debug: Import completed"
echo ""

#shellcheck disable=SC2154
echo "::group::🏗️ build //$cell/$block/$target"

#shellcheck disable=SC2086
echo "🔍 Debug: === Building Arguments ==="
build_args=(
  "--no-link"
  "--print-build-logs"
  "--log-format" "raw-with-logs"
  "--eval-store" "auto"
)

if [[ "$REMOTE_STORE" != "false" ]]; then
  echo "🔍 Debug: Adding remote store to build_args: $REMOTE_STORE"
  build_args+=(
    "--builders" "''"
    "--store" "$REMOTE_STORE"
  )
fi
echo "🔍 Debug: build_args=${build_args[*]}"
echo ""

# Note about: sed $'s/\r\033\[0m\033\[K//g'
#   works around https://discourse.nixos.org/t/nix-with-faketty/31042
echo "🔍 Debug: Starting nix build command"
echo "🔍 Debug: Building: $actionDrv^out"
start=$(date +%s)
echo "🔍 Debug: start_time=$start"
faketty nix build "${build_args[@]}" "$actionDrv^out" \
  1> /dev/null \
  2> >(sed --unbuffered $'
    s/\r\033\[0m\033\[K//g

    # match lines starting with copying
    /copying path .*/ {
      # write them to ./copylogs
      w ./copylogs
      # delete them from the stream
      d
    }
  ' >&2)

echo "🔍 Debug: Build command completed"
echo "Copied $(sed '/copying 0 .*/d' < ./copylogs | wc -l) paths during the build."
end=$(date +%s)
echo "🔍 Debug: end_time=$end"
echo -e "\033[0;32mBuilt action closure in $((end-start)) seconds\033[0m"
echo ""

echo "::endgroup::"

shopt -s lastpipe

echo "🔍 Debug: === Checking Action Type ==="
#shellcheck disable=SC2154
echo "🔍 Debug: action=$action"
if [[ "$action" != "build" ]]; then
  echo "🔍 Debug: Action is not 'build', will execute the action"
  echo ""

  echo "🔍 Debug: === Getting Output Path ==="
  echo "🔍 Debug: Running: nix derivation show \"$actionDrv^out\""
  drv_output="$(nix derivation show "$actionDrv^out")"
  echo "🔍 Debug: Raw derivation output:"
  echo "$drv_output"
  echo ""
  echo "🔍 Debug: Extracting outputs section with jq"
  echo "🔍 Debug: Outputs context:"
  echo "$drv_output" | jq '.[].outputs'
  echo ""
  echo "🔍 Debug: Parsing output path with jq -r '.[].outputs.out.path'"
  out="$(echo "$drv_output" | jq -r '.[].outputs.out.path')"
  echo "🔍 Debug: out=$out"
  echo ""

  if [[ "$REMOTE_STORE" != "false" ]] && [[ ! -e "$out" ]]; then
    echo "🔍 Debug: Output path does not exist locally and REMOTE_STORE is set"
    echo "🔍 Debug: Fetching from remote store: $REMOTE_STORE"
    echo "::group::🐟 fetch $action closure (from $REMOTE_STORE)"
    {
      start=$(date +%s)
      echo "🔍 Debug: fetch_start_time=$start"
      nix copy --from "$REMOTE_STORE" "$out" 1> /dev/null 2> >(sed --unbuffered "
  
        # delete some lines that dont make sense
        /^$/d
        /don't know how to.*/d
        \%^\s\s/nix/store/.*%d
  
        # be less noisy - extract store path only
        s/copying path '//g;s/'.*//g;
  
      " >&2)
      end=$(date +%s)
      echo "🔍 Debug: fetch_end_time=$end"
      echo -e "\033[0;32mFetched action closure in $((end-start)) seconds.\033[0m"
    }
    echo "::endgroup::"
    echo ""
  else
    echo "🔍 Debug: Output already exists locally or REMOTE_STORE is false, skipping fetch"
    echo ""
  fi

  #shellcheck disable=SC2154
  echo "🔍 Debug: === Executing Action ==="
  echo "::group::🏍️️ $action //$cell/$block/$target"
  {
    
    echo -e "\033[1;32m//$cell/$block/$target:$action\033[0m"
    echo -e "\033[1;32m.  $out\033[0m"
    echo "🔍 Debug: Sourcing action script from: $out"

    start=$(date +%s)
    echo "🔍 Debug: action_start_time=$start"
    # this trick preserves set -e & set -o pipefail from above
    #shellcheck disable=SC1090
    function _run() { . "$out"; }
    _run
    end=$(date +%s)
    echo "🔍 Debug: action_end_time=$end"
    echo -e "\033[0;32mRan action in $((end-start)) seconds.\033[0m"
  }
  echo "::endgroup::"
  echo ""
else
  echo "🔍 Debug: Action is 'build', skipping execution step"
  echo ""
fi

echo "🔍 Debug: === Script Completed ==="
