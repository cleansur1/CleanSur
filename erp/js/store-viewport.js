export function lockStoreOverlays() {
  const selectors = '#cartDrawer, #productDetailModal, #profileModal, #orderConfirmationModal, #customerAccountDialog, #storeDialog';
  const overlays = [...document.querySelectorAll(selectors)];
  let scrollPosition;
  let previousBodyStyle;
  let active;
  let lastTouchY;

  function sync() {
    const visible = overlays.filter(node => node.tagName === 'DIALOG' ? node.open : !node.classList.contains('hidden'));
    active = visible.slice().reverse().find(node => node.tagName === 'DIALOG') || visible[visible.length - 1];
    if (active && scrollPosition === undefined) {
      scrollPosition = window.scrollY;
      previousBodyStyle = document.body.getAttribute('style');
      Object.assign(document.body.style, {
        position: 'fixed', top: `-${scrollPosition}px`, left: '0', width: '100%', overflow: 'hidden'
      });
    } else if (!active && scrollPosition !== undefined) {
      if (previousBodyStyle === null) document.body.removeAttribute('style');
      else document.body.setAttribute('style', previousBodyStyle);
      window.scrollTo(0, scrollPosition);
      scrollPosition = undefined;
    }
  }

  const observer = new MutationObserver(sync);
  for (const overlay of overlays) observer.observe(overlay, { attributes: true, attributeFilter: ['open', 'class'] });
  document.addEventListener('touchstart', event => {
    lastTouchY = event.touches[0]?.clientY;
  }, { passive: true });
  document.addEventListener('touchmove', event => {
    if (!active || event.touches.length !== 1 || lastTouchY == null) return;
    const y = event.touches[0].clientY;
    const delta = y - lastTouchY;
    lastTouchY = y;
    if (!delta) return;
    const path = event.composedPath();
    const end = path.indexOf(active);
    const canScroll = end >= 0 && path.slice(0, end + 1).some(node => {
      if (!(node instanceof HTMLElement) || node.scrollHeight <= node.clientHeight + 1) return false;
      if (!/auto|scroll/.test(getComputedStyle(node).overflowY)) return false;
      return delta > 0 ? node.scrollTop > 0 : node.scrollTop + node.clientHeight < node.scrollHeight - 1;
    });
    if (!canScroll && event.cancelable) event.preventDefault();
  }, { passive: false });
  sync();
}
