/** "phone" for a narrow touch screen, else "desktop". Sent with each message so Ada can match length and layout. */
export function deviceKind(): 'phone' | 'desktop' {
  if (typeof window === 'undefined' || typeof window.matchMedia !== 'function') return 'desktop'
  const narrow = window.matchMedia('(max-width: 760px)').matches
  const touch = window.matchMedia('(pointer: coarse)').matches
  return narrow && touch ? 'phone' : 'desktop'
}
