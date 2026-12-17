export interface Transport {
  send(payload: string): void;
}

export class HttpTransport {
  send(payload: string): void {}
}
