// Copy buttons: <button data-copy="id"> copies the text of the element with that id.
// If the clipboard API is blocked, it falls back to selecting the text so Cmd+C works.
document.addEventListener('click', function (e) {
  var b = e.target.closest('[data-copy]');
  if (!b) return;
  var el = document.getElementById(b.getAttribute('data-copy'));
  var show = function (t) { b.textContent = t; setTimeout(function () { b.textContent = 'Copy'; }, 1600); };
  var fallback = function () {
    var r = document.createRange(); r.selectNodeContents(el);
    var s = window.getSelection(); s.removeAllRanges(); s.addRange(r);
    var ok = false; try { ok = document.execCommand('copy'); } catch (_) {}
    show(ok ? 'Copied' : 'Press ⌘C');
  };
  if (navigator.clipboard && navigator.clipboard.writeText) {
    navigator.clipboard.writeText(el.textContent).then(function () { show('Copied'); }, fallback);
  } else {
    fallback();
  }
});
