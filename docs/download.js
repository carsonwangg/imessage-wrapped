// Start the download a moment after the page loads, so the visit to /download is counted first.
(function () {
  var zip = 'https://github.com/carsonwangg/imessage-wrapped/releases/latest/download/iMessage-Wrapped.dmg';
  setTimeout(function () { window.location.href = zip; }, 900);
})();
