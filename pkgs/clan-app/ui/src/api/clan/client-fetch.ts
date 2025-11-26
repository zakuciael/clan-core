import { Client, Methods, Body, Header, Response } from "./types";

const API_BASE_URL = import.meta.env.VITE_API_BASE_URL as string;

const client: Client = {
  async get<Method extends Methods>(
    url: Method,
    { signal }: { signal?: AbortSignal },
  ): Promise<Response<Method>> {
    const res = await fetch(`${API_BASE_URL}/${url}`, { signal });
    return await res.json();
  },

  async post<Method extends Methods>(
    url: Method,
    {
      signal,
      body,
      header,
    }: { body: Body<Method>; signal?: AbortSignal; header?: Header },
  ): Promise<Response<Method>> {
    const op_key = header?.op_key ?? window.crypto.randomUUID();

    const res = await fetch(`${API_BASE_URL}/api/v1/${url}`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      signal,
      body: JSON.stringify({
        body,
        header: {
          ...header,
          op_key,
        },
      }),
    });
    const json = await res.json();
    // Return the body to match client-call.ts behavior
    return json.body;
  },
};

export default client;
