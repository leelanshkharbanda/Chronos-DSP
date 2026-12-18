(async () => {
  const grant = location.hash.slice(1);
  history.replaceState(null, "", "/desktop");
  const status = document.querySelector("#desktop-status");

  if (grant) {
    try {
      const result = await fetch("/desktop/session", {
        method: "POST",
        headers: { "Content-Type": "text/plain" },
        body: grant,
      });

      if (result.status === 204) {
        location.replace("/studio/projects");
        return;
      }
    } catch {
      // No diagnostics are sent from the launcher page.
    }
  }

  status.textContent = "Launch Chronos Studio again to open a private session.";
})();
