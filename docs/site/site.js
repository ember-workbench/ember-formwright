// The page is dark, so each live demo in its frame (the same origin) gets the dark theme too.
for (const frame of document.querySelectorAll('iframe[data-site-demo]')) {
  const dark = () => {
    try {
      const root = frame.contentDocument?.documentElement
      root?.setAttribute('data-fw-scheme', 'dark')
      root?.classList.add('dark')
      frame.contentDocument?.body?.style.setProperty('background', '#232427')
    } catch {
      // The frame is of another origin: it keeps the scheme of the system.
    }
  }
  dark()
  frame.addEventListener('load', dark)
}
