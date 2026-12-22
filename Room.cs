using System;
using System.Security.Cryptography;
using System.Text;

// The invitation is a random shared secret. Never put it in the relay URL.
internal sealed class Room
{
    internal readonly string Invite, Topic;
    readonly byte[] enc, mac;

    static byte[] Tag(byte[] key, byte[] bytes)
    {
        using (var h = new HMACSHA256(key)) return h.ComputeHash(bytes);
    }

    static byte[] Derive(byte[] key, string purpose)
    {
        return Tag(key, Encoding.ASCII.GetBytes("PSChat/v1/" + purpose));
    }

    static string Url64(byte[] bytes)
    {
        return Convert.ToBase64String(bytes).TrimEnd('=').Replace('/', '_').Replace('+', '-');
    }

    Room(byte[] key)
    {
        Invite = "PS1-" + Url64(key) + Url64(Derive(key, "check")).Substring(0, 4);
        Topic = "psc1-" + Url64(Derive(key, "topic")).Substring(0, 26);
        enc = Derive(key, "encryption");
        mac = Derive(key, "authentication");
    }

    internal static Room Create()
    {
        byte[] key = new byte[24];
        using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(key);
        return new Room(key);
    }

    internal string GuestCommand(string server)
    {
        var command = new StringBuilder();
        using (var reader = new System.IO.StreamReader(typeof(Room).Assembly.GetManifestResourceStream("Guest.ps1")))
        {
            string line;
            while ((line = reader.ReadLine()) != null)
            {
                line = line.Trim();
                if (line.Length == 0 || line.StartsWith("#")) continue;
                if (command.Length != 0 && command[command.Length - 1] != '{' && !line.StartsWith("}"))
                    command.Append(';');
                command.Append(line);
            }
        }
        // Inline only derived room keys and a validated HTTPS authority. Never insert nicknames or messages.
        return command.ToString().Replace("__URL__", server + "/" + Topic)
            .Replace("__KEY__", Convert.ToBase64String(enc))
            .Replace("__MAC__", Convert.ToBase64String(mac));
    }

    internal static Room Parse(string code)
    {
        if (code.Length != 40 || !code.StartsWith("PS1-", StringComparison.Ordinal)) return null;
        try
        {
            byte[] key = Convert.FromBase64String(code.Substring(4, 32).Replace('_', '/').Replace('-', '+'));
            if (key.Length != 24) return null;
            var room = new Room(key);
            return room.Invite == code ? room : null;
        }
        catch (FormatException) { return null; }
    }

    // Encrypt-then-MAC. Authenticate the full IV and ciphertext before decrypting.
    internal string Seal(string message)
    {
        byte[] plain = Encoding.UTF8.GetBytes(message);
        using (var aes = Aes.Create())
        {
            aes.Key = enc;
            aes.Mode = CipherMode.CBC;
            aes.Padding = PaddingMode.PKCS7;
            aes.GenerateIV();
            using (var encrypt = aes.CreateEncryptor())
            {
                byte[] cipher = encrypt.TransformFinalBlock(plain, 0, plain.Length);
                byte[] body = new byte[16 + cipher.Length];
                aes.IV.CopyTo(body, 0);
                cipher.CopyTo(body, 16);
                byte[] packet = new byte[body.Length + 32];
                body.CopyTo(packet, 0);
                Tag(mac, body).CopyTo(packet, body.Length);
                return Convert.ToBase64String(packet);
            }
        }
    }

    internal string Open(string wire)
    {
        if (String.IsNullOrEmpty(wire) || wire.Length > 4096) return null;
        try
        {
            byte[] packet = Convert.FromBase64String(wire);
            if (packet.Length < 64 || packet.Length % 16 != 0) return null;
            int length = packet.Length - 32;
            byte[] expected;
            using (var h = new HMACSHA256(mac)) expected = h.ComputeHash(packet, 0, length);
            int diff = 0;
            for (int i = 0; i < 32; i++) diff |= expected[i] ^ packet[length + i];
            if (diff != 0) return null;
            using (var aes = Aes.Create())
            {
                var iv = new byte[16];
                Array.Copy(packet, iv, 16);
                aes.Mode = CipherMode.CBC;
                aes.Padding = PaddingMode.PKCS7;
                using (var decrypt = aes.CreateDecryptor(enc, iv))
                    return Encoding.UTF8.GetString(decrypt.TransformFinalBlock(packet, 16, length - 16));
            }
        }
        catch (FormatException) { return null; }
        catch (CryptographicException) { return null; }
    }
}
