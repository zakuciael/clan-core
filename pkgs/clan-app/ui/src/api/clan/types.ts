import { API } from "@/api/API";

export type Methods = keyof API;

export interface Header {
  logging?: { group_path: string[] };
  op_key?: string;
}

export type Body<Method extends Methods> = API[Method]["arguments"];
export type Response<Method extends Methods> = API[Method]["return"];

export interface Client {
  get<Method extends Methods>(
    url: Method,
    opts: { signal?: AbortSignal },
  ): Promise<Response<Method>>;

  post<Method extends Methods>(
    url: Method,
    opts: { signal?: AbortSignal; body: Body<Method>; header?: Header },
  ): Promise<Response<Method>>;
}
