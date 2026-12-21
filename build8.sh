#!/bin/bash
# build8.sh — сборка 8 пакетов 3.1 (2 полных aarch64 + 6 CLI-only)
# Порядок: бэкап бинарников → aarch64 полный → удалить бинарники → 3 ipk CLI → 3 apk CLI → восстановить
set -u
cd /mnt/d/DOCS/TSPU-test || { echo "ERROR: cd failed"; exit 1; }

# --- 0. Проверки ---
command -v apk >/dev/null 2>&1 || {
  echo "ERROR: apk не в PATH. Установить: sudo cp ~/apk-tools/sbin/apk.static /usr/local/bin/apk && sudo chmod +x /usr/local/bin/apk"
  exit 1
}
echo "apk: $(apk --version)"

[ -f src/usr/bin/utlscurl ] && [ -f src/usr/bin/ytsniff ] || {
  echo "ERROR: бинарники utlscurl/ytsniff не в src/usr/bin/"
  exit 1
}
ls -lh src/usr/bin/utlscurl src/usr/bin/ytsniff

# --- 1. Бэкап бинарников в ~/tspu_bins (persistent, НЕ /tmp) ---
mkdir -p ~/tspu_bins
cp -a src/usr/bin/utlscurl src/usr/bin/ytsniff ~/tspu_bins/
ls -lh ~/tspu_bins/

# --- 2. aarch64 полный ipk ---
TSPU_IPK_ARCH=aarch64_cortex-a53 python3 build.py > /tmp/b_aa_ipk.out 2>&1
RC=$?; echo "aarch64 ipk EXIT=$RC"; [ $RC -ne 0 ] && tail -5 /tmp/b_aa_ipk.out

# --- 3. aarch64 полный apk ---
rm -rf apk-data && cp -a src apk-data
ARCH=aarch64_cortex-a53 bash build_apk.sh apk-data dist > /tmp/b_aa_apk.out 2>&1
RC=$?; echo "aarch64 apk EXIT=$RC"; [ $RC -ne 0 ] && tail -5 /tmp/b_aa_apk.out
[ -f dist/luci-app-tspu-test-3.1.apk ] && mv -fv dist/luci-app-tspu-test-3.1.apk dist/luci-app-tspu-test_3.1_aarch64_cortex-a53.apk

# --- 4. Удалить бинарники из src (CLI-only) ---
rm -f src/usr/bin/utlscurl src/usr/bin/ytsniff
echo "src/usr/bin после удаления:"; ls -la src/usr/bin/

# --- 5. 3 ipk CLI-only ---
for A in mipsel_24kc arm_cortex-a7_neon-vfpv4 arm_cortex-a15_neon-vfpv4; do
  TSPU_IPK_ARCH="$A" python3 build.py > /tmp/b_ipk_$A.out 2>&1
  RC=$?; echo "ipk $A EXIT=$RC"
  [ $RC -ne 0 ] && tail -5 /tmp/b_ipk_$A.out
done

# --- 6. Синхронизировать apk-data ← src (CLI-only) ---
rm -rf apk-data && cp -a src apk-data
echo "apk-data/usr/bin:"; ls apk-data/usr/bin/

# --- 7. 3 apk CLI-only ---
for A in mipsel_24kc arm_cortex-a7_neon-vfpv4 arm_cortex-a15_neon-vfpv4; do
  ARCH="$A" bash build_apk.sh apk-data dist > /tmp/b_apk_$A.out 2>&1
  RC=$?; echo "apk $A EXIT=$RC"
  if [ $RC -eq 0 ] && [ -f dist/luci-app-tspu-test-3.1.apk ]; then
    mv -fv dist/luci-app-tspu-test-3.1.apk "dist/luci-app-tspu-test_3.1_${A}-cli.apk"
  else
    tail -5 /tmp/b_apk_$A.out
  fi
done

# --- 8. Восстановить бинарники в src ---
cp -a ~/tspu_bins/utlscurl ~/tspu_bins/ytsniff src/usr/bin/
ls -lh src/usr/bin/utlscurl src/usr/bin/ytsniff

# --- 9. Итог ---
echo "=== FINAL dist ==="
ls -lh dist/luci-app-tspu-test_3.1_*.ipk dist/luci-app-tspu-test_3.1_*.apk