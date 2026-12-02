import type { DetectedOS } from './types';

interface NavigatorUAData {
  platform?: string;
  mobile?: boolean;
}

interface NavigatorWithUAData extends Navigator {
  userAgentData?: NavigatorUAData;
}

export function detectUserOS(): DetectedOS {
  const nav = navigator as NavigatorWithUAData;
  const uaPlatform = (nav.userAgentData?.platform ?? '').toLowerCase();
  const ua = (navigator.userAgent ?? '').toLowerCase();

  if (uaPlatform.includes('android') || ua.includes('android')) {
    return { platform: 'android', label: 'Android (ARM64)' };
  }
  if (uaPlatform.includes('win') || ua.includes('windows')) {
    return { platform: 'windows', label: 'Windows x64' };
  }
  if (
    uaPlatform.includes('linux') ||
    ua.includes('linux') ||
    ua.includes('x11')
  ) {
    return { platform: 'linux', label: 'Linux x64 (.deb)' };
  }
  return { platform: null, label: 'Другая ОС' };
}
