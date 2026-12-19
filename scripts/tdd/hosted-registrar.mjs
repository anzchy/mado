/** One persistent heavy-lock control client for hosted host registration (#1152). */

/** Default registration limit, measured from the moment a request is written to the helper. */
export const REGISTRATION_TIMEOUT_MILLISECONDS=2000;

/** Start the helper; returns {ready, request(kind,pid,{timeoutMs}), close(), pid}. */
export function startRegistrar(_options={}){
  throw new Error('startRegistrar: not implemented (#1152 stub)');
}
