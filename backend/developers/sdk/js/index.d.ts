// Types for the hushavia Node.js library.
export type ButtonSpec = [label: string, data: string] | { label: string; data?: string; link?: string; app?: string; copy?: string; inline?: string };
export type Buttons = ButtonSpec[][] | ButtonSpec[];
export interface SendOptions { buttons?: Buttons; keyboard?: (string | { label: string; share_location?: boolean })[][]; keyboardOnce?: boolean; keyboardHint?: string; hideKeyboard?: boolean; replyTo?: number; topic?: number; silent?: boolean }
export class APIError extends Error { status: number; code: string; retryAfter: number | null }
export class Person { id: number; name: string; username: string | null; isBot: boolean }
export class Conversation { id: number; kind: 'direct' | 'group' | 'channel'; title: string }
export class Message {
  id: number; conversation: Conversation; author: Person; text: string; command: string | null; args: string;
  replyTo: number | null; topic: number | null; attachment: { kind: string; file_id: string; size?: number; mime?: string; name?: string | null } | null;
  readonly chatId: number; raw: any;
  reply(text: string, options?: SendOptions): Promise<any>;
  answer(text: string, options?: SendOptions): Promise<any>;
  download(): Promise<Buffer>;
}
export class Press { id: string; data: string; messageId: number; conversation: Conversation; author: Person; answered: boolean;
  answer(notice?: string, o?: { alert?: boolean; link?: string }): Promise<any>; edit(text?: string | null, o?: { buttons?: Buttons }): Promise<any>; send(text: string, o?: SendOptions): Promise<any> }
export class Search { id: string; query: string; author: Person; reply(results: { id: string; title: string; subtitle?: string; text: string; image?: string; buttons?: Buttons }[]): Promise<any> }
export class AppData { data: string; button: string; conversation: Conversation; author: Person; answer(text: string, o?: SendOptions): Promise<any> }
type H<T> = (x: T) => any;
export class Bot {
  constructor(key?: string, options?: { base?: string; concurrency?: number; retries?: number });
  me: { id: number; username: string; name: string } | null;
  call(method: string, params?: Record<string, any>): Promise<any>;
  getMe(): Promise<any>;
  send(to: number, text: string, options?: SendOptions): Promise<any>;
  sendPhoto(to: number, photo: string | Buffer, text?: string, o?: { buttons?: Buttons; filename?: string }): Promise<any>;
  sendFile(to: number, file: string | Buffer, text?: string, o?: { buttons?: Buttons; filename?: string }): Promise<any>;
  edit(to: number, message: number, text: string, o?: { buttons?: Buttons }): Promise<any>;
  delete(to: number, message: number): Promise<any>; pin(to: number, message: number): Promise<any>; unpin(to: number, message: number): Promise<any>;
  forward(to: number, from: number, message: number): Promise<any>; react(to: number, message: number, emoji: string): Promise<any>;
  sendPoll(to: number, question: string, options: string[], o?: { anonymous?: boolean; multiple?: boolean; quiz?: { correct: number; explanation?: string }; closesIn?: number }): Promise<any>;
  sendPlace(to: number, lat: number, lng: number, title?: string): Promise<any>;
  sendContact(to: number, name: string, o?: { phone?: string; email?: string }): Promise<any>;
  typing(to: number, activity?: 'typing' | 'photo' | 'video' | 'file' | 'voice' | 'sticker'): Promise<any>;
  setCommands(cmds: Record<string, string> | { name: string; about: string }[]): Promise<any>;
  conversation(to: number): Promise<any>; member(to: number, person: number): Promise<any>;
  fileInfo(fileId: string): Promise<any>; download(fileId: string): Promise<Buffer>;
  createInvoice(to: number, title: string, amount: number, reference: string): Promise<any>;
  getInvoice(reference: string): Promise<any>; refundInvoice(reference: string): Promise<any>;
  loginExchange(code: string, redirectUri: string): Promise<{ id: number; first_name: string; last_name: string; username: string | null; avatar_url: string | null }>;
  loginUrl(redirectUri: string, state: string): string;
  command(names: string | string[], fn: H<Message>): this;
  message(fn: H<Message>): this; message(filter: RegExp | string | { kinds: string[] } | ((m: Message) => boolean), fn: H<Message>): this;
  button(fn: H<Press>): this; button(match: string | RegExp | { prefix: string }, fn: H<Press>): this;
  inline(fn: H<Search>): this; appData(fn: H<AppData>): this; on(kind: string, fn: H<any>): this; catch(fn: (e: any, event: any) => any): this;
  process(event: any): Promise<void>;
  startPolling(o?: { after?: number; wait?: number }): Promise<void>; stop(): void; run(o?: { after?: number; wait?: number }): Promise<void>;
  setWebhook(url: string, o?: { secret?: string; dropPending?: boolean }): Promise<{ url: string; secret: string }>;
  removeWebhook(o?: { dropPending?: boolean }): Promise<any>;
  handleWebhook(rawBody: Buffer | string, signatureHeader: string, secret: string): Promise<boolean>;
  runWebhook(secret: string, o?: { port?: number; path?: string; host?: string }): import('http').Server;
}
export function buttons(rows: Buttons): any;
export function verifyHook(rawBody: Buffer | string, header: string, secret: string): boolean;
export function miniLogin(initData: string, key: string, consume: (id: string, expiresUnix: number) => boolean | Promise<boolean>): Promise<any | null>;
export const version: string;
