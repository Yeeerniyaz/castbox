import './styles.css';
import {
  iconArrowUpRight,
  iconBrand,
  iconCheck,
  iconCopy,
  iconDownload,
  platformIcon,
} from './icons';
import { detectUserOS } from './osDetect';
import { formatBytes, loadDownloadsManifest } from './releases';
import type {
  DetectedOS,
  DownloadsManifest,
  PlatformDownloads,
} from './types';

function escapeHtml(text: string): string {
  return text
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function shortSha(sha: string): string {
  return `${sha.slice(0, 10)}…${sha.slice(-6)}`;
}

function renderPlatformCard(
  platform: PlatformDownloads,
  version: string,
  isRecommended: boolean,
): string {
  const p = platform.primary;
  const altsHtml =
    platform.alternatives.length > 0
      ? `<div class="alt-list">
          ${platform.alternatives
            .map(
              (alt) => `
            <div class="alt-row">
              <a class="alt-link" href="${escapeHtml(alt.url)}" rel="noopener">
                ${escapeHtml(alt.label)} ${iconArrowUpRight}
              </a>
              <span class="alt-size">${formatBytes(alt.sizeBytes)}</span>
            </div>`,
            )
            .join('')}
        </div>`
      : '';

  const cliHtml = platform.installCommand
    ? `<div class="cli-box">
        <code>${escapeHtml(platform.installCommand)}</code>
        <button
          type="button"
          class="sha-btn"
          data-copy="${escapeHtml(platform.installCommand)}"
          aria-label="Скопировать команду установки"
        >
          ${iconCopy}<span>Копировать</span>
        </button>
      </div>`
    : '';

  const shaHtml = p.sha256
    ? `<button
        type="button"
        class="sha-btn"
        data-copy="${escapeHtml(p.sha256)}"
        title="SHA-256: ${escapeHtml(p.sha256)}"
      >
        ${iconCopy}<span>SHA-256: ${shortSha(p.sha256)}</span>
      </button>`
    : '';

  const winHintHtml =
    platform.id === 'windows'
      ? `<details class="win-hint">
          <summary>Если Windows показала SmartScreen</summary>
          <p>
            Нажмите <strong>«Подробнее»</strong> → <strong>«Выполнить в любом случае»</strong>.
            Для доверенного запуска без предупреждений скачайте <code>Castbox-Windows.zip</code>
            и один раз запустите <code>Установить_сертификат_доверия.cmd</code> от имени администратора.
          </p>
        </details>`
      : '';

  return `
    <article class="platform-card${isRecommended ? ' is-recommended' : ''}">
      <div>
        <div class="platform-top">
          <div class="platform-id">
            <span class="platform-icon">${platformIcon(platform.id)}</span>
            <div>
              <h3 class="platform-name">${escapeHtml(platform.name)}</h3>
              <div class="platform-arch">${escapeHtml(platform.arch)}</div>
            </div>
          </div>
          ${isRecommended ? '<span class="badge-current">Ваша ОС</span>' : ''}
        </div>
        <p class="platform-req" style="margin-top: 14px;">${escapeHtml(platform.requirements)}</p>
      </div>

      <div class="artifact-block">
        <a class="btn-primary artifact-primary" href="${escapeHtml(p.url)}" rel="noopener">
          ${iconDownload}
          <span>Скачать ${escapeHtml(p.label)}</span>
        </a>
        <div class="artifact-meta">
          <span>v${escapeHtml(version)} · ${formatBytes(p.sizeBytes)}</span>
          ${shaHtml}
        </div>
        ${altsHtml}
        ${cliHtml}
        ${winHintHtml}
      </div>
    </article>`;
}

function renderApp(manifest: DownloadsManifest, detected: DetectedOS): string {
  const recommendedPlatform =
    manifest.platforms.find((p) => p.id === detected.platform) ??
    manifest.platforms[0];
  const heroArtifact = recommendedPlatform.primary;

  const sourceLabel =
    manifest.source === 'github'
      ? 'GitHub Releases (актуальный релиз)'
      : 'Зеркало castbox.nrty.dev';

  const heroCtaLabel = detected.platform
    ? `Скачать для ${recommendedPlatform.name} — v${manifest.version}`
    : `Скачать Castbox v${manifest.version}`;

  return `
    <header class="header">
      <div class="container header-inner">
        <a class="brand" href="#top" aria-label="Castbox">
          ${iconBrand}
          <span>Castbox</span>
          <span class="version-pill">v${escapeHtml(manifest.version)}</span>
        </a>
        <nav class="nav" aria-label="Навигация">
          <a href="#download">Скачать</a>
          <a href="#how-it-works">Подключение</a>
          <a href="#specs">Спецификация</a>
          <a href="#support">Поддержка</a>
        </nav>
      </div>
    </header>

    <main id="top">
      <section class="hero">
        <div class="container">
          <div class="hero-eyebrow">
            <span class="status-dot"></span>
            <span>Релиз v${escapeHtml(manifest.version)} · Windows, Android, Linux</span>
          </div>
          <h1>Удалённый доступ к компьютерам без регистрации и лишних окон.</h1>
          <p class="hero-lead">
            Castbox соединяет устройства напрямую по P2P и локальной сети с сквозным шифрованием.
            Запустите приложение, передайте Castbox ID и одноразовый код — управление экраном,
            файлами и терминалом готово за секунды.
          </p>
          <div class="hero-actions">
            <a class="btn-primary" href="${escapeHtml(heroArtifact.url)}" rel="noopener">
              ${iconDownload}
              <span>${escapeHtml(heroCtaLabel)}</span>
            </a>
            <a class="btn-secondary" href="#download">
              <span>Все платформы (${manifest.platforms.length})</span>
            </a>
            <a class="btn-secondary" href="${escapeHtml(manifest.releaseUrl)}" target="_blank" rel="noopener noreferrer">
              <span>Релиз на GitHub</span>
              ${iconArrowUpRight}
            </a>
          </div>
          <div class="hero-meta">
            <span>Определена система: <code>${escapeHtml(detected.label)}</code></span>
            <span>Файл: <code>${escapeHtml(heroArtifact.fileName)}</code> (${formatBytes(heroArtifact.sizeBytes)})</span>
            <span>Источник: <code>${escapeHtml(sourceLabel)}</code></span>
          </div>
        </div>
      </section>

      <section id="download" class="section">
        <div class="container">
          <div class="section-head">
            <div>
              <div class="section-label">Клиенты</div>
              <h2>Скачать Castbox v${escapeHtml(manifest.version)}</h2>
            </div>
            <p class="section-sub">Официальные сборки для поддерживаемых платформ с контрольными суммами SHA-256.</p>
          </div>
          <div class="downloads-grid">
            ${manifest.platforms
              .map((platform) =>
                renderPlatformCard(
                  platform,
                  manifest.version,
                  platform.id === detected.platform,
                ),
              )
              .join('')}
          </div>
        </div>
      </section>

      <section id="how-it-works" class="section">
        <div class="container">
          <div class="section-head">
            <div>
              <div class="section-label">Сценарий работы</div>
              <h2>Подключение за три шага</h2>
            </div>
            <p class="section-sub">Без создания аккаунтов, логинов и облачных подписок.</p>
          </div>
          <div class="steps-grid">
            <div class="step-card">
              <div class="step-num">01</div>
              <h3>Откройте Castbox на обоих устройствах</h3>
              <p>
                Установите клиент и запустите его. Приложение открывается сразу без регистрации,
                а статус услуги и оставшееся время доступа отображаются прямо в верхней панели.
              </p>
            </div>
            <div class="step-card">
              <div class="step-num">02</div>
              <h3>Скопируйте Castbox ID и код</h3>
              <p>
                На удалённом ПК нажмите кнопку «ID + код» в карточке «Ваш Castbox ID» и отправьте
                данные партнёру. При необходимости можно задать постоянный пароль в настройках безопасности.
              </p>
            </div>
            <div class="step-card">
              <div class="step-num">03</div>
              <h3>Подключитесь и сохраните по категории</h3>
              <p>
                Введите Castbox ID в поле «Подключиться к устройству», выберите режим (Экран, Файлы,
                Камера, Терминал или TCP-туннель) и сохраните устройство с именем и категорией для быстрого поиска.
              </p>
            </div>
          </div>
        </div>
      </section>

      <section id="specs" class="section">
        <div class="container">
          <div class="section-head">
            <div>
              <div class="section-label">Технические параметры</div>
              <h2>Спецификация</h2>
            </div>
            <p class="section-sub">Фактические возможности и требования Castbox v${escapeHtml(manifest.version)}.</p>
          </div>
          <div class="specs-grid">
            <div class="spec-cell">
              <div class="spec-key">Поддерживаемые ОС</div>
              <div class="spec-val">Windows, Android, Linux</div>
              <div class="spec-desc">Windows 10/11 (x64 .exe/.msi), Android 5.1+ (ARM64 .apk), Ubuntu/Debian (x64 .deb, служба castbox.service).</div>
            </div>
            <div class="spec-cell">
              <div class="spec-key">Транспорт и сеть</div>
              <div class="spec-val">P2P + прямой LAN + релей</div>
              <div class="spec-desc">UDP/TCP/IPv6 hole-punching, WebRTC и прямой локальный доступ включены по умолчанию; при строгом NAT включается резервный релей.</div>
            </div>
            <div class="spec-cell">
              <div class="spec-key">Шифрование</div>
              <div class="spec-val">Сквозное E2EE (NaCl)</div>
              <div class="spec-desc">Обмен ключами Curve25519 и шифрование трафика сеанса между клиентами; одноразовый или постоянный пароль доступа.</div>
            </div>
            <div class="spec-cell">
              <div class="spec-key">Режим конфиденциальности</div>
              <div class="spec-val">Скрытие экрана на Windows</div>
              <div class="spec-desc">Во время сеанса можно скрыть удалённый экран фирменным тёмным окном Castbox и заблокировать локальный ввод.</div>
            </div>
            <div class="spec-cell">
              <div class="spec-key">Локальная организация</div>
              <div class="spec-val">Имена, категории, без входа</div>
              <div class="spec-desc">Аккаунты и пароли входа отключены. Все сохранённые ПК, их имена и категории хранятся локально на устройстве.</div>
            </div>
            <div class="spec-cell">
              <div class="spec-key">Модель доступа</div>
              <div class="spec-val">ПК и смартфоны</div>
              <div class="spec-desc">Смартфоны подключаются к активным ПК без ограничений; на ПК статус и срок действия услуги видны в шапке с быстрым копированием HWID.</div>
            </div>
          </div>
        </div>
      </section>

      <section id="support" class="section">
        <div class="container">
          <div class="support-bar">
            <div>
              <h3>Поддержка и продление доступа</h3>
              <p>Для продления услуги на ПК передайте администратору ваш Castbox ID или код устройства (HWID) из окна статуса услуги.</p>
            </div>
            <div class="support-links">
              <a class="btn-primary" href="https://t.me/yeeeerniyaz" target="_blank" rel="noopener noreferrer">
                <span>Telegram @yeeeerniyaz</span>
                ${iconArrowUpRight}
              </a>
              <a class="btn-secondary" href="https://wa.me/77066066323" target="_blank" rel="noopener noreferrer">
                <span>WhatsApp +7 706 606 63 23</span>
                ${iconArrowUpRight}
              </a>
            </div>
          </div>
        </div>
      </section>
    </main>

    <footer class="footer">
      <div class="container footer-inner">
        <span>© ${new Date().getFullYear()} Castbox Remote Desktop · v${escapeHtml(manifest.version)}</span>
        <div class="footer-links">
          <a href="https://castbox.nrty.dev/privacy" target="_blank" rel="noopener noreferrer">Конфиденциальность</a>
          <a href="https://castbox.nrty.dev/security" target="_blank" rel="noopener noreferrer">Безопасность</a>
          <a href="${escapeHtml(manifest.releaseUrl)}" target="_blank" rel="noopener noreferrer">GitHub Releases</a>
        </div>
      </div>
    </footer>`;
}

function bindCopyButtons(root: HTMLElement): void {
  root.addEventListener('click', async (event) => {
    const target = (event.target as HTMLElement | null)?.closest<HTMLButtonElement>(
      'button[data-copy]',
    );
    if (!target) return;
    const text = target.dataset.copy;
    if (!text) return;

    try {
      await navigator.clipboard.writeText(text);
    } catch {
      const area = document.createElement('textarea');
      area.value = text;
      area.style.position = 'fixed';
      area.style.opacity = '0';
      document.body.appendChild(area);
      area.select();
      document.execCommand('copy');
      document.body.removeChild(area);
    }

    const originalHtml = target.innerHTML;
    target.innerHTML = `${iconCheck}<span>Скопировано</span>`;
    window.setTimeout(() => {
      target.innerHTML = originalHtml;
    }, 1600);
  });
}

async function bootstrap(): Promise<void> {
  const root = document.getElementById('app');
  if (!root) return;

  const detected = detectUserOS();
  try {
    const manifest = await loadDownloadsManifest();
    root.innerHTML = renderApp(manifest, detected);
    bindCopyButtons(root);
  } catch (err) {
    root.innerHTML = `
      <main class="container" style="padding: 80px 24px;">
        <h1>Castbox Remote Desktop</h1>
        <p>Не удалось загрузить список сборок. Скачайте актуальную версию напрямую на
          <a href="https://github.com/Yeeerniyaz/castbox/releases" style="text-decoration: underline;">GitHub Releases</a>.
        </p>
      </main>`;
    console.error(err);
  }
}

void bootstrap();
