#!/usr/bin/env bash
# Re-sync cloud.infero.net page mirrors into docs/upstream/
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PAGE_ID="bg-a4796aec3f"
BASE="https://cloud.infero.net/pages/${PAGE_ID}"
DEST="${ROOT}/docs/upstream/${PAGE_ID}"
UA="Thursday-upstream-sync/1.0"
META_DIR="$(mktemp -d)"
trap 'rm -rf "${META_DIR}"' EXIT

mkdir -p "${DEST}"

fetch() {
  local name="$1"
  local url="${BASE}/${name}"
  local out="${DEST}/${name}"
  local tmp headers code old_hash new_hash etag last_mod key
  tmp="$(mktemp "${META_DIR}/body.XXXXXX")"
  headers="$(mktemp "${META_DIR}/hdr.XXXXXX")"
  code="$(curl -sL -A "${UA}" -D "${headers}" -o "${tmp}" -w "%{http_code}" "${url}")"
  if [[ "${code}" != "200" ]]; then
    echo "FAIL ${code} ${url}" >&2
    return 1
  fi
  old_hash=""
  if [[ -f "${out}" ]]; then
    old_hash="$(shasum -a 256 "${out}" | awk '{print $1}')"
  fi
  mv "${tmp}" "${out}"
  new_hash="$(shasum -a 256 "${out}" | awk '{print $1}')"
  etag="$(awk 'BEGIN{IGNORECASE=1} /^etag:/{sub(/\r$/,""); sub(/^[^:]+:[[:space:]]*/,""); print; exit}' "${headers}")"
  last_mod="$(awk 'BEGIN{IGNORECASE=1} /^last-modified:/{sub(/\r$/,""); sub(/^[^:]+:[[:space:]]*/,""); print; exit}' "${headers}")"
  key="${name//./_}"
  printf '%s' "${new_hash}" > "${META_DIR}/${key}.sha256"
  printf '%s' "${etag}" > "${META_DIR}/${key}.etag"
  printf '%s' "${last_mod}" > "${META_DIR}/${key}.lmod"
  wc -c < "${out}" | tr -d ' ' > "${META_DIR}/${key}.size"
  if [[ -n "${old_hash}" && "${old_hash}" != "${new_hash}" ]]; then
    echo "CHANGED ${name}  ${old_hash:0:12}… → ${new_hash:0:12}…"
  elif [[ -n "${old_hash}" ]]; then
    echo "SAME    ${name}  ${new_hash:0:12}…"
  else
    echo "NEW     ${name}  ${new_hash:0:12}…"
  fi
}

echo "Syncing ${BASE} → ${DEST}"
# index.html lives at directory URL
fetch_index() {
  local name="index.html"
  local url="${BASE}/"
  local out="${DEST}/${name}"
  local tmp headers code old_hash new_hash etag last_mod key
  tmp="$(mktemp "${META_DIR}/body.XXXXXX")"
  headers="$(mktemp "${META_DIR}/hdr.XXXXXX")"
  code="$(curl -sL -A "${UA}" -D "${headers}" -o "${tmp}" -w "%{http_code}" "${url}")"
  if [[ "${code}" != "200" ]]; then
    echo "FAIL ${code} ${url}" >&2
    return 1
  fi
  old_hash=""
  if [[ -f "${out}" ]]; then
    old_hash="$(shasum -a 256 "${out}" | awk '{print $1}')"
  fi
  mv "${tmp}" "${out}"
  new_hash="$(shasum -a 256 "${out}" | awk '{print $1}')"
  etag="$(awk 'BEGIN{IGNORECASE=1} /^etag:/{sub(/\r$/,""); sub(/^[^:]+:[[:space:]]*/,""); print; exit}' "${headers}")"
  last_mod="$(awk 'BEGIN{IGNORECASE=1} /^last-modified:/{sub(/\r$/,""); sub(/^[^:]+:[[:space:]]*/,""); print; exit}' "${headers}")"
  key="index_html"
  printf '%s' "${new_hash}" > "${META_DIR}/${key}.sha256"
  printf '%s' "${etag}" > "${META_DIR}/${key}.etag"
  printf '%s' "${last_mod}" > "${META_DIR}/${key}.lmod"
  wc -c < "${out}" | tr -d ' ' > "${META_DIR}/${key}.size"
  if [[ -n "${old_hash}" && "${old_hash}" != "${new_hash}" ]]; then
    echo "CHANGED ${name}  ${old_hash:0:12}… → ${new_hash:0:12}…"
  elif [[ -n "${old_hash}" ]]; then
    echo "SAME    ${name}  ${new_hash:0:12}…"
  else
    echo "NEW     ${name}  ${new_hash:0:12}…"
  fi
}

fetch "BEING.md"
fetch "README.md"
fetch "README_zh.md"
fetch_index

DOC_LINE="$(sed -n '3p' "${DEST}/BEING.md" | tr -d '\r')"
DOC_VERSION="$(printf '%s' "${DOC_LINE}" | sed -n 's/.*草稿 \(v[0-9.]*\).*/\1/p')"
DOC_DATE="$(printf '%s' "${DOC_LINE}" | sed -n 's/.*· \([0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\).*/\1/p')"
SYNCED_AT="$(date +%Y-%m-%dT%H:%M:%S%z)"

read_meta() {
  local key="$1" field="$2"
  local path="${META_DIR}/${key}.${field}"
  if [[ -f "${path}" ]]; then
    cat "${path}"
  fi
}

python3 - "${DEST}" "${PAGE_ID}" "${BASE}" "${DOC_VERSION}" "${DOC_DATE}" "${DOC_LINE}" "${SYNCED_AT}" \
  "$(read_meta BEING_md sha256)" "$(read_meta BEING_md size)" "$(read_meta BEING_md etag)" "$(read_meta BEING_md lmod)" \
  "$(read_meta README_zh_md sha256)" "$(read_meta README_zh_md size)" "$(read_meta README_zh_md etag)" "$(read_meta README_zh_md lmod)" \
  "$(read_meta README_md sha256)" "$(read_meta README_md size)" "$(read_meta README_md etag)" "$(read_meta README_md lmod)" \
  "$(read_meta index_html sha256)" "$(read_meta index_html size)" "$(read_meta index_html etag)" "$(read_meta index_html lmod)" \
<<'PY'
import json, sys

(
    dest, page_id, base, doc_version, doc_date, doc_line, synced_at,
    being_sha, being_size, being_etag, being_lmod,
    zh_sha, zh_size, zh_etag, zh_lmod,
    en_sha, en_size, en_etag, en_lmod,
    idx_sha, idx_size, idx_etag, idx_lmod,
) = sys.argv[1:]

def meta(sha, size, etag, lmod, url, role):
    return {
        "url": url,
        "role": role,
        "sha256": sha,
        "bytes": int(size),
        "http_etag": etag or None,
        "http_last_modified": lmod or None,
    }

manifest = {
    "page_id": page_id,
    "source_page": base + "/",
    "document_title": "养一个 being：搭建指南",
    "document_version": doc_version or None,
    "document_date": doc_date or None,
    "document_header_line": doc_line or None,
    "synced_at": synced_at,
    "files": {
        "BEING.md": meta(being_sha, being_size, being_etag, being_lmod, base + "/BEING.md", "zh-CN canonical (for agents)"),
        "README_zh.md": meta(zh_sha, zh_size, zh_etag, zh_lmod, base + "/README_zh.md", "zh-CN alias (same as BEING.md on sync date)"),
        "README.md": meta(en_sha, en_size, en_etag, en_lmod, base + "/README.md", "en"),
        "index.html": meta(idx_sha, idx_size, idx_etag, idx_lmod, base + "/", "remote viewer shell (loads BEING.md)"),
    },
    "notes": [
        "Product decisions live in docs/BEING_PRODUCT_PLAN.md; do not edit upstream mirrors to match the product.",
        "Re-run scripts/sync-upstream.sh periodically; if sha256 changes, diff and decide whether the plan needs updates.",
    ],
}
path = f"{dest}/SYNC.json"
with open(path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, ensure_ascii=False, indent=2)
    f.write("\n")
print(f"Wrote {path}")
print(f"document_version={manifest['document_version']} document_date={manifest['document_date']}")
PY
