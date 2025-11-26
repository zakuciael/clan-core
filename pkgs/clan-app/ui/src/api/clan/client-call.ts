import { Client, Methods, Body, Header, Response } from "./types";

export class MethodNotFoundError extends Error {
  constructor(method: string) {
    super(`Cannot call clan non-existant method: ${method}`);
    this.name = "MethodNotFoundError";
  }
}

async function call<Method extends Methods>(
  method: Method,
  {
    body,
    header,
    signal,
  }: {
    body?: Body<Method>;
    header?: Header;
    signal?: AbortSignal;
  } = {},
): Promise<Response<Method>> {
  const fn = (
    window as unknown as Record<
      Method,
      (args: { body?: Body<Method>; header?: Header }) => Promise<{
        body: Response<Method>;
        header: Record<string, unknown>;
      }>
    >
  )[method];
  if (typeof fn != "function") {
    throw new MethodNotFoundError(method);
  }

  const taskId = window.crypto.randomUUID();
  let isDone = false;
  signal?.addEventListener("abort", async () => {
    if (isDone) return;
    await call("delete_task", { body: { task_id: taskId } });
  });

  const res = await fn({
    body,
    header: {
      ...header,
      op_key: taskId,
    },
  });
  isDone = true;

  if (res.body.status == "error") {
    const err = res.body.errors[0];
    throw new Error(`${err.message}: ${err.description}`);
  }

  return res.body;
}

const client: Client = {
  async get(url, { signal }) {
    return await call(url, { signal });
  },
  async post(url, { signal, body, header }) {
    return await call(url, { signal, body, header });
  },
};

export default client;
