#!/bin/sh
# Read-only preflight; stable never falls back to ad-hoc signing.
set -eu
case "${1:-development}" in
  development|beta) exit 0 ;;
  stable)
    case "${ASCEND_CODESIGN_IDENTITY:-}" in
      'Developer ID Application: '*) ;;
      *) echo 'Stable requires ASCEND_CODESIGN_IDENTITY (Developer ID Application).' >&2; exit 1 ;;
    esac
    test -n "${ASCEND_NOTARY_PROFILE:-}" || { echo 'Stable requires ASCEND_NOTARY_PROFILE.' >&2; exit 1; }
    ;;
  *) echo 'Release mode must be development, beta or stable.' >&2; exit 2 ;;
esac
