#!/bin/bash
# Certificate authority for servers outside AWS that reach the packages through CloudFront (06-external-access.yaml).
# Run it on a machine you trust and keep external-ca/ca.key offline: whoever has this key can issue valid certificates.
# Usage: external-ca.sh create | sign CSR [DAYS] | serial CERTIFICATE
set -euo pipefail
cd "$(dirname "$0")"
DIR=${CA_DIR:-external-ca}
die() { echo "$*" >&2; exit 1; }
# CA_PASSPHRASE protects the key without a prompt, for example in a test. Without it openssl asks for the passphrase.
pass() { [ -z "${CA_PASSPHRASE:-}" ] || printf '%s\n' "-$1" env:CA_PASSPHRASE; }
serial() { openssl x509 -in "$1" -noout -serial | cut -d= -f2 | tr 'A-F' 'a-f' | sed 's/^0*//'; }

case ${1:-} in
  create)
    # openssl leaves an empty file if the two passphrases differ, so only a file with content counts
    [ ! -s "$DIR/ca.key" ] || die "$DIR/ca.key already exists. A new CA would invalidate all certificates."
    umask 077; mkdir -p "$DIR"
    echo '*' > "$DIR/.gitignore"      # Git never sees the key
    mapfile -t p < <(pass passout)
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:secp384r1 -sha384 -days "${CA_DAYS:-3650}" "${p[@]}" \
      -subj "/CN=${CA_NAME:-Gentoo external clients}" -keyout "$DIR/ca.key" -out "$DIR/ca.pem" \
      -addext 'basicConstraints=critical,CA:TRUE,pathlen:0' -addext 'keyUsage=critical,keyCertSign,cRLSign'
    chmod 644 "$DIR/ca.pem"
    echo "CA certificate for \"deploy.sh external\": $DIR/ca.pem"
    echo "Private key, keep it offline: $DIR/ca.key" ;;
  sign)
    { [ $# -eq 2 ] || [ $# -eq 3 ]; } || die "Usage: $0 sign CSR [DAYS]"
    [ -s "$DIR/ca.key" ] || die "No CA in $DIR, run: bash $0 create"
    csr=$(realpath "$2"); out=${csr%.*}.crt
    openssl req -in "$csr" -noout -verify 2>/dev/null || die "$2 is not a valid certificate request"
    mapfile -t p < <(pass passin)
    # the server created the key itself, the request contains only the public part
    openssl x509 -req -in "$csr" -CA "$DIR/ca.pem" -CAkey "$DIR/ca.key" "${p[@]}" -sha384 -days "${3:-90}" \
      -set_serial "0x$(openssl rand -hex 16)" -out "$out" \
      -extfile <(printf 'basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=clientAuth\n') 2>/dev/null
    echo "certificate: $out"
    openssl x509 -in "$out" -noout -subject -enddate
    echo "serial for \"deploy.sh revoke\": $(serial "$out")" ;;
  serial)
    [ $# -eq 2 ] || die "Usage: $0 serial CERTIFICATE"
    serial "$2" ;;
  *) die "Usage: $0 create | sign CSR [DAYS] | serial CERTIFICATE" ;;
esac
