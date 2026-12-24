/**
 * A protobuf message, read without its schema. YouTube puts two of them inside its JSON as
 * base64url text: a format's `xtags` (`audio-track.ts`) and the player answer of a waiting
 * stream's trailer (`trailer.ts`).
 *
 * Unlike the rest of the parser this throws, on anything that does not read as a message to its
 * very end. A protobuf carries no name and no type, so reading to the end is the only sign that
 * the bytes are one; both callers answer null for the ones that are not (hard invariant 4).
 */

export interface ProtobufField {
  field: number;
  /** What a length-delimited field holds: text, bytes or a message. Null for a number. */
  bytes: Buffer | null;
}

/** base64url or plain base64, padded or not. */
export function decodeBase64Url(encoded: string): Buffer {
  return Buffer.from(encoded.replace(/-/g, '+').replace(/_/g, '/'), 'base64');
}

export function readMessage(message: Buffer): ProtobufField[] {
  const fields: ProtobufField[] = [];
  let at = 0;

  /** Exact up to 2^53, which covers every tag and length. A 64-bit number is only stepped over. */
  const varint = (): number => {
    let value = 0;
    for (let index = 0; index < 10; index++) {
      const byte = message[at++];
      if (byte === undefined) throw new Error('a number is cut off');
      value += (byte & 0x7f) * 2 ** (7 * index);
      if ((byte & 0x80) === 0) return value;
    }
    throw new Error('a number is too long');
  };
  const take = (length: number): Buffer => {
    if (length > message.length - at) throw new Error('a field overruns the message');
    return message.subarray(at, (at += length));
  };

  while (at < message.length) {
    const tag = varint();
    const field = Math.floor(tag / 8);
    if (field === 0) throw new Error('not a field');
    let bytes: Buffer | null = null;
    switch (tag % 8) {
      case 0:
        varint();
        break;
      case 1:
        take(8);
        break;
      case 2:
        bytes = take(varint());
        break;
      case 5:
        take(4);
        break;
      default:
        throw new Error('not a field');
    }
    fields.push({ field, bytes });
  }
  return fields;
}
