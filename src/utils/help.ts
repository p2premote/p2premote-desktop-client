import { openExternal, SITE_ORIGIN } from '../runtime/bridge'

export function openHelp(locale: string, topic = ''): Promise<void> {
  const language = locale.startsWith('en') ? 'en' : 'zh'
  return openExternal(`${SITE_ORIGIN}/${language}/docs${topic ? `/${topic}` : ''}`)
}
