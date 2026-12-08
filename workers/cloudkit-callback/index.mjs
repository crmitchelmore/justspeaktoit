// A standalone staging origin for the existing CloudKit callback. No account,
// storage or signing bindings. Only the registered callback path is served.
import { cloudKitSignIn } from '../../landing-page/_worker.js';

export default {
  fetch(request) {
    const url = new URL(request.url);
    if (url.pathname !== '/cloudkit-sign-in') {
      return new Response(null, {status: 404, headers: {'Cache-Control': 'no-store'}});
    }
    return cloudKitSignIn(request, url);
  },
};
