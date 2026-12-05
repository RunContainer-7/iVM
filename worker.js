// Serves the iVM documentation site (./docs) as static assets.
// Adds one convenience: /install resolves to /install.html.

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const path = url.pathname;

    if (path.endsWith("/")) {
      return env.ASSETS.fetch(new URL(path + "index.html", url).toString());
    }

    if (!path.includes(".")) {
      const page = await env.ASSETS.fetch(new URL(path + ".html", url).toString());
      if (page.status !== 404) return page;
    }

    return env.ASSETS.fetch(request);
  },
};
