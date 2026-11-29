(() => {
  const overlays = 'dialog, [id$="modal" i].fixed, [id$="dialog" i].fixed, [role="dialog"].fixed';
  const closeControls = 'button[aria-label^="Cerrar"], button[title="Cerrar"], button[onclick*="close" i], button[onclick*="classList.add(\'hidden\')"], button.close-purchase-detail, button[id$="Close"], button[data-close], button:has([data-lucide="x"])';

  function enhance(modal) {
    const native = modal.matches('dialog');
    if (native ? !modal.open : modal.classList.contains('hidden')) return;
    const panel = native ? modal : modal.firstElementChild;
    if (!panel) return;

    if (panel.hasAttribute('data-cs-modal-header')) return;
    const toolbar = panel.querySelector(':scope > .cs-modal-toolbar');
    if (toolbar) return;

    const controls = Array.from(panel.querySelectorAll(closeControls)).filter(button =>
      button.closest(overlays) === modal && !button.closest('.cs-modal-toolbar')
    );
    const original = controls.find(button => /^(?:×|✕|x)$/i.test(button.textContent.trim()) ||
      button.querySelector('[data-lucide="x"], .lucide-x')) || controls[0];
    if (original) {
      original.dataset.csModalClose = '';

    }

    const bar = document.createElement('div');
    bar.className = 'cs-modal-toolbar';
    const close = document.createElement('button');
    close.type = 'button';
    close.dataset.csModalClose = '';
    close.setAttribute('aria-label', 'Cerrar ventana');
    close.className = 'cs-modal-close';
    close.textContent = '×';
    close.addEventListener('click', () => {
      if (original?.isConnected && original.disabled) return;
      if (original?.isConnected) {
        original.click();
      } else if (native) {
        const cancel = new Event('cancel', {cancelable:true});
        if (modal.dispatchEvent(cancel)) modal.close('cancel');
      } else if (modal.id === 'assistedCheckoutModal') {
        modal.remove();
      } else {
        modal.classList.add('hidden');
        if (modal.style.display) modal.style.display = 'none';
      }
    });
    if (original && (/^(?:×|✕|x)$/i.test(original.textContent.trim()) ||
      original.querySelector('[data-lucide="x"], .lucide-x'))) original.hidden = true;
    const body = document.createElement('div');
    body.className = 'cs-modal-body';
    body.append(...panel.childNodes);
    bar.append(close);
    panel.classList.add('cs-modal-scroll');
    panel.append(bar, body);
  }

  function scan() { document.querySelectorAll(overlays).forEach(enhance); }

  let queued = false;
  new MutationObserver(() => {
    if (queued) return;
    queued = true;
    requestAnimationFrame(() => { queued = false; scan(); });
  }).observe(document.body, {childList:true,subtree:true,attributes:true,attributeFilter:['class','open']});
  scan();
})();
