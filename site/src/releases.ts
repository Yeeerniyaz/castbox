import type {
  DownloadArtifact,
  DownloadsManifest,
  GitHubReleaseAsset,
  GitHubReleaseResponse,
} from './types';

function extractVersion(tag: string, fallback: string): string {
  const match = tag.match(/(\d+\.\d+\.\d+(?:[-+][\w.-]+)?)/);
  return match ? match[1] : fallback;
}

function extractSha256(digest?: string): string | undefined {
  if (!digest) return undefined;
  const cleaned = digest.replace(/^sha256:/i, '').trim();
  return /^[a-f0-9]{64}$/i.test(cleaned) ? cleaned.toLowerCase() : undefined;
}

function mergeArtifact(
  artifact: DownloadArtifact,
  assets: GitHubReleaseAsset[],
  keepMirrorUrl: boolean,
): DownloadArtifact {
  if (!artifact.githubAssetPattern) {
    return artifact;
  }
  const needle = artifact.githubAssetPattern.toLowerCase();
  const matched = assets.find((a) => a.name.toLowerCase().includes(needle));
  if (!matched) {
    return artifact;
  }
  const ghSha = extractSha256(matched.digest);
  return {
    ...artifact,
    fileName: keepMirrorUrl ? artifact.fileName : matched.name,
    url: keepMirrorUrl ? artifact.url : matched.browser_download_url,
    sizeBytes: keepMirrorUrl
      ? artifact.sizeBytes
      : matched.size > 0
        ? matched.size
        : artifact.sizeBytes,
    sha256: keepMirrorUrl ? artifact.sha256 : (ghSha ?? artifact.sha256),
  };
}

async function fetchWithTimeout(url: string, timeoutMs: number): Promise<Response> {
  const controller = new AbortController();
  const timer = window.setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetch(url, {
      signal: controller.signal,
      headers: { Accept: 'application/vnd.github+json' },
    });
  } finally {
    window.clearTimeout(timer);
  }
}

async function fetchGitHubRelease(
  repo: string,
  fallbackTag: string,
): Promise<GitHubReleaseResponse | null> {
  const endpoints = [
    `https://api.github.com/repos/${repo}/releases/latest`,
    `https://api.github.com/repos/${repo}/releases/tags/${fallbackTag}`,
  ];
  for (const endpoint of endpoints) {
    try {
      const resp = await fetchWithTimeout(endpoint, 3500);
      if (!resp.ok) continue;
      const data = (await resp.json()) as GitHubReleaseResponse;
      if (data && Array.isArray(data.assets) && data.assets.length > 0) {
        return data;
      }
    } catch {
      // Fallback to next endpoint or static downloads.json
    }
  }
  return null;
}

export async function loadDownloadsManifest(): Promise<DownloadsManifest> {
  const staticResp = await fetch('/downloads.json', { cache: 'no-cache' });
  if (!staticResp.ok) {
    throw new Error(`Failed to load /downloads.json: ${staticResp.status}`);
  }
  const fallback = (await staticResp.json()) as DownloadsManifest;
  const base: DownloadsManifest = { ...fallback, source: 'fallback' };

  const ghRelease = await fetchGitHubRelease(base.repo, base.tag);
  if (!ghRelease) {
    return base;
  }

  return {
    ...base,
    version: extractVersion(ghRelease.tag_name, base.version),
    tag: ghRelease.tag_name || base.tag,
    releaseUrl: ghRelease.html_url || base.releaseUrl,
    updatedAt: ghRelease.published_at || base.updatedAt,
    source: 'github',
    platforms: base.platforms.map((platform) => {
      // Keep signed Windows installers from castbox.nrty.dev/downloads/ instead of unsigned CI assets
      const keepMirror = platform.id === 'windows';
      return {
        ...platform,
        primary: mergeArtifact(platform.primary, ghRelease.assets, keepMirror),
        alternatives: platform.alternatives.map((alt) =>
          mergeArtifact(alt, ghRelease.assets, keepMirror),
        ),
      };
    }),
  };
}

export function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return '—';
  const mb = bytes / (1024 * 1024);
  return `${mb.toFixed(1)} МБ`;
}
