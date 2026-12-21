const demo = document.querySelector('#demo')
const play = document.querySelector('#play')
async function toggle() {
  if (!demo.paused) return demo.pause()
  demo.controls = true
  try {
    await demo.play()
    demo.scrollIntoView({block:'center'})
  } catch { play.querySelector('span').textContent = 'Retry demo' }
}
play.onclick = toggle
demo.onclick = () => { if (!demo.controls) toggle() }
demo.onplay = () => play.querySelector('span').textContent = 'Pause demo'
demo.onpause = () => play.querySelector('span').textContent = 'Resume demo'
demo.onended = () => {
  demo.controls = false
  demo.load()
  play.querySelector('span').textContent = 'Replay demo'
}
const slides = [
  ['search','Type “links from Safari” to narrow the shelf by app and content type.'],
  ['image','Find a screenshot by a word inside it. Right-click to copy the recognized text.'],
  ['tabs','Drag a clip onto a tab. Right-click the tab to rename it, change its color or move it.']
]
const image = document.querySelector('#showcase img')
const buttons = document.querySelectorAll('[data-slide]')
buttons.forEach((button,index) => button.onclick = () => {
  buttons.forEach(other => other.setAttribute('aria-pressed',String(other === button)))
  const [name,text] = slides[index]
  image.src = 'assets/' + name + '.png'
  image.alt = text
  document.querySelector('#description').textContent = text
  if(!matchMedia('(prefers-reduced-motion: reduce)').matches)
    image.animate([{opacity:.3,transform:'translateY(12px) scale(.98)'}, {opacity:1,transform:'none'}],{duration:350,easing:'cubic-bezier(.2,.8,.2,1)'})
})
function showInstall() { if(location.hash === '#install') document.querySelector('#install').open = true }
window.addEventListener('hashchange',showInstall)
showInstall()
