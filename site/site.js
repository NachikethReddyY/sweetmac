document.documentElement.classList.add('js')
const reduce = matchMedia('(prefers-reduced-motion: reduce)')

// Demo video
const demo = document.querySelector('#demo')
const play = document.querySelector('#play')
const bigplay = document.querySelector('#bigplay')
const screen = document.querySelector('#screen')
const label = text => play.querySelector('span').textContent = text
async function toggle() {
  if (!demo.paused) return demo.pause()
  demo.controls = true
  try {
    await demo.play()
    screen.scrollIntoView({block: 'center', behavior: reduce.matches ? 'auto' : 'smooth'})
  } catch { label('Retry demo') }
}
play.onclick = toggle
bigplay.onclick = toggle
demo.onclick = () => { if (!demo.controls) toggle() }
demo.onplay = () => { screen.classList.add('playing'); label('Pause demo') }
demo.onpause = () => label('Resume demo')
demo.onended = () => {
  demo.controls = false
  demo.load()
  screen.classList.remove('playing')
  label('Replay demo')
}

// Clipboard showcase
const slides = [
  ['search', 'Type “links from Safari” to narrow the shelf by app and content type.'],
  ['image', 'Find a screenshot by a word inside it. Right-click to copy the recognized text.'],
  ['tabs', 'Drag a clip onto a tab. Right-click the tab to rename it, change its color or move it.']
]
const image = document.querySelector('#showcase img')
const buttons = document.querySelectorAll('[data-slide]')
buttons.forEach((button, index) => button.onclick = () => {
  buttons.forEach(other => other.setAttribute('aria-pressed', String(other === button)))
  const [name, text] = slides[index]
  image.src = 'assets/' + name + '.png'
  image.alt = text
  document.querySelector('#description').textContent = text
  if (!reduce.matches)
    image.animate([{opacity: .2, transform: 'translateY(14px) scale(.97)', filter: 'blur(6px)'}, {opacity: 1, transform: 'none', filter: 'blur(0)'}], {duration: 520, easing: 'cubic-bezier(.16,1,.3,1)'})
})
slides.forEach(([name]) => { const img = new Image(); img.src = 'assets/' + name + '.png' })

// Reveal on scroll, key press, and dock section highlight
const seen = new IntersectionObserver(entries => entries.forEach(entry => {
  if (!entry.isIntersecting) return
  entry.target.classList.add(entry.target.classList.contains('keys') ? 'press' : 'in')
  seen.unobserve(entry.target)
}), {threshold: .25})
document.querySelectorAll('.reveal, .keys').forEach(el => seen.observe(el))

const links = new Map([...document.querySelectorAll('.dock a[href^="#"]:not(.brand)')].map(a => [a.hash.slice(1), a]))
const spy = new IntersectionObserver(entries => entries.forEach(entry => {
  const link = links.get(entry.target.id)
  if (link) entry.isIntersecting ? link.setAttribute('aria-current', 'true') : link.removeAttribute('aria-current')
}), {rootMargin: '-45% 0px -50% 0px'})
links.forEach((_, id) => { const el = document.getElementById(id); if (el) spy.observe(el) })

// Open install help when linked
function showInstall() {
  if (location.hash !== '#install') return
  document.querySelector('#install').open = true
}
window.addEventListener('hashchange', showInstall)
document.querySelectorAll('a[href="#install"]').forEach(a => a.addEventListener('click', () => document.querySelector('#install').open = true))
showInstall()
