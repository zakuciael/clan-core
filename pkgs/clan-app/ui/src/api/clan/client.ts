import callClient from "./client-call";
import fetchClient from "./client-fetch";

const backend = import.meta.env.VITE_API_BACKEND as "http" | "native";

const client = backend === "http" ? fetchClient : callClient;

export default client;
