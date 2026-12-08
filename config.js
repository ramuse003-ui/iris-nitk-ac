/* IRIS client configuration.
 * Only the project URL and the PUBLISHABLE key belong here. The publishable key
 * is designed to be public; all protection comes from Row Level Security.
 * Never put a secret / service_role key in this file or anywhere in the repo.
 */
window.IRIS_CONFIG = {
  supabaseUrl: "https://hjxlnupdwlqvxlglmhlj.supabase.co",
  supabasePublishableKey: "sb_publishable_-NGFno7QHUlD0sCy2QmUgA_zREPiD9d",
  // Roll numbers are mapped to synthetic auth emails: <roll>@<this domain>.
  // example.com is reserved for documentation and accepted by Supabase Auth.
  authEmailDomain: "iris-app.example.com",
  photoBucket: "avatars",
  deleteFunction: "delete-account"
};
