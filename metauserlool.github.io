name: Build Quest APK
on:
  workflow_dispatch:
  push:
    branches: [main]
    paths: ['site/**', 'scripts/**', '.github/workflows/**']
permissions:
  contents: write
  pages: write
  id-token: write
concurrency:
  group: build
  cancel-in-progress: false
jobs:
  build:
    runs-on: ubuntu-latest
    timeout-minutes: 30
    environment:
      name: github-pages
      url: ${{ steps.pages.outputs.page_url }}
    env:
      KEY_PASSWORD: ${{ secrets.KEY_PASSWORD }}
    steps:
      - uses: actions/checkout@v4
      - name: Проверка настроек
        run: |
          REPO="${GITHUB_REPOSITORY#*/}"
          WANT="${GITHUB_REPOSITORY_OWNER}.github.io"
          [ "${REPO,,}" = "${WANT,,}" ] || { echo "::error::Репозиторий должен называться $WANT"; exit 1; }
          [ ${#KEY_PASSWORD} -ge 16 ] || { echo "::error::Добавьте секрет KEY_PASSWORD (минимум 16 символов)"; exit 1; }
      - uses: actions/setup-java@v4
        with: { distribution: temurin, java-version: '17' }
      - uses: actions/setup-node@v4
        with: { node-version: '20' }
      - name: Ключ подписи (создаётся один раз, хранится зашифрованным)
        run: |
          KS="$RUNNER_TEMP/release.jks"
          if [ -f signing/release.jks.enc ]; then
            openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -in signing/release.jks.enc -out "$KS" -pass env:KEY_PASSWORD
          else
            keytool -genkeypair -keystore "$KS" -alias iamrat -keyalg RSA -keysize 2048 -validity 10000 \
              -storepass:env KEY_PASSWORD -keypass:env KEY_PASSWORD -dname "CN=I AM RAT"
            mkdir -p signing
            openssl enc -aes-256-cbc -pbkdf2 -iter 600000 -salt -in "$KS" -out signing/release.jks.enc -pass env:KEY_PASSWORD
            git config user.name github-actions
            git config user.email github-actions@users.noreply.github.com
            git add signing/release.jks.enc
            git commit -m "Ключ подписи (зашифрован)"
            git push
          fi
          SHA=$(keytool -list -v -keystore "$KS" -alias iamrat -storepass:env KEY_PASSWORD | awk '/SHA256:/{print $2; exit}')
          echo "KEYSTORE=$KS" >> "$GITHUB_ENV"
          echo "SHA256=$SHA" >> "$GITHUB_ENV"
      - name: Конфиг APK и assetlinks
        run: OWNER="$GITHUB_REPOSITORY_OWNER" BUILD="$GITHUB_RUN_NUMBER" python3 scripts/make_twa.py
      - name: Three.js внутрь сайта
        run: |
          npm pack three@0.170.0
          tar -xzf three-0.170.0.tgz
          cp package/build/three.module.js site/
      - uses: actions/configure-pages@v5
      - uses: actions/upload-pages-artifact@v3   # v3 не выбрасывает папку .well-known
        with: { path: site }
      - id: pages
        uses: actions/deploy-pages@v4
      - name: Ждём публикацию сайта
        run: |
          U="https://${GITHUB_REPOSITORY_OWNER,,}.github.io"
          for i in $(seq 1 30); do
            curl -fs "$U/.well-known/assetlinks.json" | grep -q "$SHA256" && curl -fsI "$U/icons/icon-512.png" >/dev/null && exit 0
            sleep 10
          done
          echo "::error::Сайт не обновился"; exit 1
      - name: Android SDK и Bubblewrap от Meta
        run: |
          SDKM="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
          yes | "$SDKM" --licenses >/dev/null || true
          "$SDKM" "build-tools;34.0.0" "platform-tools"
          [ -e "$ANDROID_HOME/bin" ] || ln -s "$ANDROID_HOME/cmdline-tools/latest/bin" "$ANDROID_HOME/bin"
          npm install -g @meta-quest/bubblewrap-cli@1.24.1
          mkdir -p ~/.bubblewrap
          echo "{\"jdkPath\":\"$JAVA_HOME\",\"androidSdkPath\":\"$ANDROID_HOME\"}" > ~/.bubblewrap/config.json
      - name: Сборка APK
        run: |
          export BUBBLEWRAP_KEYSTORE_PASSWORD="$KEY_PASSWORD" BUBBLEWRAP_KEY_PASSWORD="$KEY_PASSWORD"
          (cd twa && bubblewrap update --skipVersionUpgrade)
          python3 scripts/patch_manifest.py
          (cd twa && bubblewrap build --skipPwaValidation)
          "$ANDROID_HOME/build-tools/34.0.0/apksigner" verify --print-certs twa/app-release-signed.apk
          cp twa/app-release-signed.apk IAmRat-quest.apk
      - uses: actions/upload-artifact@v4
        with: { name: IAmRat-APK, path: IAmRat-quest.apk }
      - name: Сгенерированный Android-проект (без ключей)
        uses: actions/upload-artifact@v4
        with:
          name: android-project
          path: |
            twa/
            !twa/**/build/
            !twa/**/.gradle/
            !twa/*.apk
            !twa/*.aab
