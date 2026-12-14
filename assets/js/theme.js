(() => {
  const systemTheme = () => matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";

  const updateButtons = () => {
    const {themeSource, theme} = document.documentElement.dataset;
    const selected = themeSource === "system" ? "system" : theme;
    document.querySelectorAll("[data-phx-theme]").forEach(button => {
      button.setAttribute("aria-pressed", String(button.dataset.phxTheme === selected));
    });
  };

  const setTheme = (theme) => {
    if (theme === "system") {
      localStorage.removeItem("phx:theme");
      document.documentElement.setAttribute("data-theme", systemTheme());
      document.documentElement.setAttribute("data-theme-source", "system");
    } else {
      localStorage.setItem("phx:theme", theme);
      document.documentElement.setAttribute("data-theme", theme);
      document.documentElement.setAttribute("data-theme-source", "user");
    }
    updateButtons();
  };
  if (!document.documentElement.hasAttribute("data-theme")) {
    setTheme(localStorage.getItem("phx:theme") || "system");
  }
  window.addEventListener("storage", (e) => e.key === "phx:theme" && setTheme(e.newValue || "system"));
  document.addEventListener("DOMContentLoaded", updateButtons);
  document.addEventListener("click", event => {
    const button = event.target.closest("[data-phx-theme]");
    if (button) setTheme(button.dataset.phxTheme);
  });

  matchMedia("(prefers-color-scheme: dark)").addEventListener("change", (e) => {
    if (document.documentElement.getAttribute("data-theme-source") === "system") {
      document.documentElement.setAttribute("data-theme", systemTheme());
    }
  });
})();
