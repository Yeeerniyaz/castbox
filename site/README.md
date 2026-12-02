# Castbox Site

Изолированный клиентский лендинг и страница загрузок **Castbox Remote Desktop** (`Windows`, `Android`, `Linux`).

## Стек
- **Vite + TypeScript** (без тяжёлых фреймворков)
- Автоопределение ОС (`navigator.userAgentData` с фолбэком на `navigator.userAgent`)
- Интеграция с GitHub Releases API (`Yeeerniyaz/castbox`) + статический фолбэк `public/downloads.json` с SHA-256
- Production-доставка через `nginx:1.27-alpine` (gzip, `immutable` для `/assets/`, `no-cache` для `index.html` и `downloads.json`, `/health`)

## Локальный запуск
```bash
cd site
npm install
npm run dev
```

## Проверка типов и production-сборка
```bash
cd site
npm run typecheck
npm run build
```
Собранная статика сохраняется в `site/dist/`.

## Сборка и запуск в Docker
```bash
cd site
docker build -t castbox-site:latest .
docker run -d --name castbox-site -p 8088:80 --restart unless-stopped castbox-site:latest
```

Проверка healthcheck:
```bash
curl -i http://127.0.0.1:8088/health
```
