// Types for the hushavia Node.js library.
export type ButtonSpec = [label: string, data: string] | { label: string; data?: string; link?: string; app?: string; copy?: string; inline?: string; current_chat?: boolean };
export type Buttons = ButtonSpec[][] | ButtonSpec[];
export interface SendOptions { effect?: 'confetti' | 'hearts' | 'balloons' | 'fireworks'; business?: string; clientId?: string; buttons?: Buttons; keyboard?: (string | { label: string; share_location?: boolean })[][]; keyboardOnce?: boolean; keyboardHint?: string; hideKeyboard?: boolean; replyTo?: number; topic?: number; silent?: boolean }
export class APIError extends Error { status: number; code: string; retryAfter: number | null }
export class Person { id: number; name: string; username: string | null; isBot: boolean }
export class Conversation { id: number; kind: 'direct' | 'group' | 'channel'; title: string }
export class Message {
  id: number; conversation: Conversation; author: Person; text: string; command: string | null; args: string;
  album: string | null; replyTo: number | null; topic: number | null; attachment: { kind: string; file_id: string; size?: number; mime?: string; name?: string | null } | null;
  place: { lat: number; lng: number; live_until?: string } | null; dice: { emoji: string; value: number } | null; sticker: { sticker: string; emoji: string | null; pack: number | null } | null;
  effect: string | null; paid: { price: number; payload: string | null } | null; business: string | null;
  readonly chatId: number; raw: any; readonly state: StateContext; [extra: string]: any;
  reply(text: string, options?: SendOptions): Promise<any>;
  answer(text: string, options?: SendOptions): Promise<any>;
  download(): Promise<Buffer>;
}
export class Press { id: string; data: string; messageId: number; conversation: Conversation; author: Person; answered: boolean; readonly state: StateContext; [extra: string]: any;
  answer(notice?: string, o?: { alert?: boolean; link?: string }): Promise<any>; edit(text?: string | null, o?: { buttons?: Buttons }): Promise<any>; send(text: string, o?: SendOptions): Promise<any> }
export class Search { id: string; query: string; author: Person; reply(results: { id: string; title: string; subtitle?: string; text: string; image?: string; buttons?: Buttons }[]): Promise<any> }
export class AppData { data: string; button: string; conversation: Conversation; author: Person; answer(text: string, o?: SendOptions): Promise<any> }
type H<T> = (x: T) => any;
/** A filter: F…, a RegExp / string (text or button data), or a function. */
export type FilterLike<T = any> = Filter | RegExp | string | ((x: T) => boolean | Promise<boolean>);
export interface HandlerOptions { state?: string | string[] | Record<string, string> | '*'; kinds?: string[]; prefix?: string }
type Arg<T> = FilterLike<T> | HandlerOptions;
export class Filter {
  check(event: any): Promise<boolean>;
  and(...others: FilterLike[]): Filter; or(...others: FilterLike[]): Filter; not(): Filter;
}
/** F.text, F.author.id, F.attachment.kind … then .eq() .ne() .gt() .gte() .lt() .lte() .in() .startsWith() .endsWith()
 *  .includes() .match() .func(); .lower() .trim() .length() change the value first. On its own: "there is one". */
export interface FPath extends Filter {
  eq(v: any): Filter; ne(v: any): Filter; gt(v: any): Filter; gte(v: any): Filter; lt(v: any): Filter; lte(v: any): Filter;
  in(values: Iterable<any>): Filter; startsWith(...p: string[]): Filter; endsWith(...p: string[]): Filter; includes(v: any): Filter;
  match(rx: RegExp | string): Filter; func(fn: (v: any) => boolean): Filter;
  lower(): FPath; trim(): FPath; length(): FPath;
  readonly [key: string]: any;
}
export const F: FPath;
export function and(...f: FilterLike[]): Filter;
export function or(...f: FilterLike[]): Filter;
export function not(f: FilterLike): Filter;
/** states('Signup', ['name', 'phone']) → { name: 'Signup.name', phone: 'Signup.phone' } */
export function states<K extends string>(group: string, names: K[]): Readonly<Record<K, string>>;
export interface Storage { get(key: string): Promise<[string | null, Record<string, any>]>; put(key: string, state: string | null, data: Record<string, any>): Promise<void> }
export class MemoryStorage implements Storage { get(key: string): Promise<[string | null, Record<string, any>]>; put(key: string, state: string | null, data: Record<string, any>): Promise<void> }
export class RedisStorage extends MemoryStorage {
  constructor(client: { get(key: string): Promise<string | null>; set(key: string, value: string): Promise<any>; del(key: string): Promise<any> }, prefix: string)
}
export class FileStorage extends MemoryStorage { constructor(file?: string) }
export class StateContext {
  get(): Promise<string | null>; set(step: string | null): Promise<void>; data(): Promise<Record<string, any>>;
  update(values: Record<string, any>): Promise<Record<string, any>>; clear(): Promise<void>;
}
export type Middleware = (event: any, next: () => Promise<any>) => any;
export interface Job { name: string; done: boolean; cancel(): void }
export class Router {
  constructor(name?: string);
  include(...routers: Router[]): this;
  /** Runs around this router's handlers (on the bot: around every event). */
  use(fn: Middleware): this;
  command(names: string | string[], ...args: [...Arg<Message>[], H<Message>]): this;
  message(...args: [...Arg<Message>[], H<Message>]): this;
  button(...args: [...Arg<Press>[], H<Press>]): this;
  businessMessage(...args: [...Arg<Message>[], H<Message>]): this;
  inline(...args: [...FilterLike<Search>[], H<Search>]): this;
  appData(...args: [...FilterLike<AppData>[], H<AppData>]): this;
  on(kind: string, ...args: [...FilterLike[], H<any>]): this;
}
import { Methods } from './methods';
export { Rights } from './methods';
export type MediaOptions = Pick<SendOptions, 'buttons' | 'clientId' | 'silent' | 'topic' | 'replyTo'> & {filename?: string; duration?: number};
export type MediaItem = {type: 'photo' | 'video' | 'audio' | 'voice' | 'document'; caption?: string; duration?: number} &
  ({media: string; file?: never} | {file: string | Buffer; filename?: string; media?: never});
export interface Bot extends Methods {}
export class Bot extends Router {
  plugin<T>(factory: (options: T) => Router, options: T): this;
  plugin(factory: () => Router): this;
  updateProfile(options: { name?: string; description?: string; appUrl?: string }): Promise<boolean>;
  pollEvents(options?: {after?: number; wait?: number; max?: number; allowed_updates?: string[]}): Promise<any>;
  editButtons(to: number, message: number, rows: Buttons): Promise<any>;
  answerButton(press: string, notice?: string, options?: {alert?: boolean; link?: string}): Promise<any>;
  answerInline(search: string, results: object[]): Promise<any>;
  sendVideo(to: number, file: string | Buffer, text?: string, options?: MediaOptions): Promise<any>;
  sendVoice(to: number, file: string | Buffer, text?: string, options?: MediaOptions): Promise<any>;
  sendAudio(to: number, file: string | Buffer, text?: string, options?: MediaOptions): Promise<any>;
  sendAlbum(to: number, items: MediaItem[], options?: MediaOptions): Promise<any[]>;
  replaceMedia(to: number, message: number, item: MediaItem, options?: {buttons?: Buttons}): Promise<any>;

  constructor(key?: string, options?: { base?: string; concurrency?: number; retries?: number; storage?: Storage });
  me: { id: number; username: string; name: string } | null;
  call(method: string, params?: Record<string, any>): Promise<any>;
  getMe(): Promise<any>;
  send(to: number, text: string, options?: SendOptions): Promise<any>;
  sendPhoto(to: number, photo: string | Buffer, text?: string, o?: { buttons?: Buttons; clientId?: string; filename?: string }): Promise<any>;
  sendFile(to: number, file: string | Buffer, text?: string, o?: { buttons?: Buttons; clientId?: string; filename?: string }): Promise<any>;
  edit(to: number, message: number, text: string, o?: { buttons?: Buttons }): Promise<any>;
  delete(to: number, message: number): Promise<any>; pin(to: number, message: number): Promise<any>; unpin(to: number, message: number): Promise<any>;
  forward(to: number, from: number, message: number): Promise<any>; react(to: number, message: number, emoji: string): Promise<any>;
  sendPoll(to: number, question: string, options: string[], o?: { anonymous?: boolean; multiple?: boolean; quiz?: { correct: number; explanation?: string }; closesIn?: number }): Promise<any>;
  sendPlace(to: number, lat: number, lng: number, title?: string, o?: { liveMinutes?: 15 | 60 | 480; buttons?: any; clientId?: string }): Promise<any>;
  updatePlace(to: number, message: number, lat: number, lng: number, o?: { heading?: number; accuracy?: number }): Promise<any>;
  stopPlace(to: number, message: number): Promise<any>;
  sendDice(to: number, emoji?: '🎲' | '🎯' | '🎳' | '🏀' | '⚽' | '🎰', o?: { buttons?: any; clientId?: string }): Promise<any>;
  sendRoundVideo(to: number, file: string | Buffer, o?: { filename?: string; buttons?: any; clientId?: string; silent?: boolean; replyTo?: number; topic?: number; duration?: number }): Promise<any>;
  setTitle(to: number, title: string): Promise<boolean>;
  setDescription(to: number, description: string): Promise<boolean>;
  setPhoto(to: number, photo: string | Buffer, o?: { filename?: string }): Promise<boolean>;
  removePhoto(to: number): Promise<boolean>;
  setPermissions(to: number, switches: Partial<MemberPermissions>): Promise<MemberPermissions>;
  createInvite(to: number, o?: { name?: string; expireHours?: number; limit?: number }): Promise<InviteLink>;
  invites(to: number): Promise<{ primary: string | null; links: InviteLink[] }>;
  revokeInvite(to: number, link: string): Promise<InviteLink>;
  newPrimaryInvite(to: number): Promise<{ link: string }>;
  limit(to: number, person: number, switches: Partial<MemberPermissions>, o?: { minutes?: number }): Promise<MemberPermissions & { until: string | null }>;
  profilePhotos(person: number): Promise<{ total: number; photos: { file_id: string; url: string; width: number; height: number }[] }>;
  createStickerPack(title: string, name?: string): Promise<StickerPack>;
  stickerPack(pack: number | string): Promise<StickerPack>;
  deleteStickerPack(pack: number | string): Promise<boolean>;
  addSticker(pack: number | string, image: string | Buffer, emoji?: string, o?: { filename?: string }): Promise<{ sticker: string; emoji: string; url: string }>;
  removeSticker(sticker: string): Promise<boolean>;
  sendSticker(to: number, sticker: string, o?: { buttons?: any; clientId?: string }): Promise<any>;
  sendContact(to: number, name: string, o?: { phone?: string; email?: string }): Promise<any>;
  typing(to: number, activity?: 'typing' | 'photo' | 'video' | 'file' | 'voice' | 'sticker', o?: { business?: string }): Promise<any>;
  businessConnection(connection: string): Promise<{ id: string; person: any; private_chat: number; can_reply: boolean; can_post_stories: boolean; enabled: boolean; since: string }>;
  postStory(business: string, file: string | Buffer, caption?: string, o?: { everyone?: boolean; filename?: string }): Promise<{ id: number; expires_at: string }>;
  sendGift(person: number, amount: number, note?: string): Promise<{ id: number; person: number; amount: number; sent_at: string; budget_left: number }>;
  giftBudget(): Promise<{ budget: number; spent: number; left: number }>;
  sendPaid(to: number, file: string | Buffer | { fileId: string | number }, price: number, text?: string, o?: { payload?: string; buttons?: Buttons; clientId?: string; filename?: string }): Promise<any>;
  paidBuyers(message: number): Promise<{ buyers: { person: any; amount: number; paid_at: string }[] }>;
  boosts(to: number): Promise<{ promoted_until: string | null; boosts: { id: string; by: any; days: number; coins: number; added_at: string; ends_at: string }[] }>;
  setCommands(cmds: Record<string, string> | { name: string; about: string }[]): Promise<any>;
  conversation(to: number): Promise<any>; member(to: number, person: number): Promise<any>;
  fileInfo(fileId: string): Promise<any>; download(fileId: string): Promise<Buffer>;
  createInvoice(to: number, title: string, amount: number, reference: string): Promise<any>;
  getInvoice(reference: string): Promise<any>; refundInvoice(reference: string): Promise<any>;
  loginExchange(code: string, redirectUri: string): Promise<{ id: number; first_name: string; last_name: string; username: string | null; avatar_url: string | null }>;
  loginUrl(redirectUri: string, state: string): string;
  catch(fn: (e: any, event: any) => any): this;
  state(conversation: number | Conversation, person: number | Person): StateContext;
  every(o: { seconds?: number; minutes?: number; hours?: number; now?: boolean }, fn: () => any): Job;
  daily(time: string, fn: () => any): Job;
  daily(time: string, o: { tz?: string; days?: string | (string | number)[] }, fn: () => any): Job;
  later(seconds: number, fn: (...a: any[]) => any, ...args: any[]): Job;
  schedule(name: string, seconds: number, fn: () => any, options?: { repeat?: boolean }): Promise<void>;
  drain(): Promise<void>;
  startJobs(): this;
  process(event: any): Promise<boolean>;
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
export class Menu {
  constructor(columns?: number);
  add(label: string, action: string | {data: string} | {link: string} | {app: string} | {inline: string} | {copy: string}): this;
  build(page?: number, size?: number, prefix?: string): ButtonSpec[][];
}
export class I18n {
  constructor(catalogs: Record<string, Record<string, string>>, fallback?: string);
  t(locale: string, key: string, values?: Record<string, unknown>): string;
}
export class TestBot extends Bot {
  constructor(fixtures?: Record<string, any>, options?: ConstructorParameters<typeof Bot>[1]);
  calls: [string, Record<string, any>, unknown][];
  feed(text: string, chat?: number, user?: number): Promise<boolean>;
}
export interface MemberPermissions { media: boolean; voice: boolean; polls: boolean; stickers: boolean; links: boolean }
export interface InviteLink { link: string; name: string | null; joined: number; limit: number | null; expires_at: string | null; revoked: boolean; expired: boolean }
export interface StickerPack { pack: number; name: string | null; title: string; mine: boolean; stickers: { sticker: string; emoji: string; url: string }[] }
