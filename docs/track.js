// Counts clicks on anything marked data-track="Event name" as a Vercel Analytics custom event.
// Sends only the event name, the page and which button. Nothing about the visitor.
window.va = window.va || function () { (window.vaq = window.vaq || []).push([].slice.call(arguments)); };
document.addEventListener('click', function (e) {
  var el = e.target.closest('[data-track]');
  if (!el) return;
  var data = { page: location.pathname };
  if (el.getAttribute('data-where')) data.where = el.getAttribute('data-where');
  window.va('event', { name: el.getAttribute('data-track'), data: data });
});
