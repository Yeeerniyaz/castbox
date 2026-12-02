export type PlatformId = 'windows' | 'android' | 'linux';

export interface DownloadArtifact {
  label: string;
  fileName: string;
  githubAssetPattern?: string;
  url: string;
  sizeBytes: number;
  sha256?: string;
}

export interface PlatformDownloads {
  id: PlatformId;
  name: string;
  arch: string;
  requirements: string;
  primary: DownloadArtifact;
  alternatives: DownloadArtifact[];
  installCommand?: string;
}

export interface DownloadsManifest {
  product: string;
  version: string;
  tag: string;
  repo: string;
  releaseUrl: string;
  updatedAt: string;
  source?: 'github' | 'fallback';
  platforms: PlatformDownloads[];
}

export interface DetectedOS {
  platform: PlatformId | null;
  label: string;
}

export interface GitHubReleaseAsset {
  name: string;
  size: number;
  browser_download_url: string;
  digest?: string;
}

export interface GitHubReleaseResponse {
  tag_name: string;
  html_url: string;
  published_at?: string;
  assets: GitHubReleaseAsset[];
}
