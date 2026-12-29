defmodule Undoc.Pdf.Crypt do
  @moduledoc false
  # Many encrypted PDFs open without asking for a password: the user password
  # is empty, and the encryption only restricts printing or editing. For the
  # others there is the `:password` option, which takes the password of the user or
  # the one of the owner. Only streams are decrypted, since no text comes from other strings.

  import Bitwise

  # What fills a password up to 32 bytes.
  @padding <<0x28BF4E5E4E758A4164004E56FFFA01082E2E00B6D0683E802F0CA9FE6453697A::256>>

  # The method and the key, or nil when the file isn't encrypted.
  def key(trailers, get, password) do
    if trailer = Enum.find(trailers, & &1["Encrypt"]) do
      dict = get.(trailer["Encrypt"]) || %{}
      dict = Map.new(dict, fn {name, value} -> {name, get.(value)} end)

      id =
        case get.(trailer["ID"]) do
          [{:string, id} | _] -> id
          _ -> ""
        end

      passwords = Enum.uniq(["", password || ""])

      {method(dict, get),
       Enum.find_value(passwords, &file_key(dict, id, &1)) ||
         raise(Undoc.Error, reason: :encrypted)}
    end
  end

  def decrypt(data, {:none, _key}, _number, _generation), do: data

  def decrypt(data, {:rc4, key}, number, generation),
    do: rc4(object_key(key, number, generation, ""), data)

  def decrypt(data, {:aes128, key}, number, generation),
    do: aes(:aes_128_cbc, object_key(key, number, generation, "sAlT"), data)

  def decrypt(data, {:aes256, key}, _number, _generation), do: aes(:aes_256_cbc, key, data)

  defp method(%{"V" => version}, _get) when version in [1, 2], do: :rc4

  defp method(%{"V" => version, "CF" => filters, "StmF" => {:name, name}}, get)
       when version in [4, 5] do
    case get.(filters[name])["CFM"] do
      {:name, "V2"} -> :rc4
      {:name, "AESV2"} -> :aes128
      {:name, "AESV3"} -> :aes256
      _ -> :none
    end
  end

  defp method(%{"V" => version}, _get) when version in [4, 5], do: :none
  defp method(_dict, _get), do: raise(Undoc.Error, reason: :encrypted)

  # nil when the password is not the right one.
  defp file_key(%{"R" => revision, "U" => {:string, user}} = dict, _id, password)
       when revision in [5, 6] do
    <<user::binary-48, _::binary>> = user
    {:string, <<owner::binary-48, _::binary>>} = dict["O"]
    password = binary_part(password, 0, min(byte_size(password), 127))

    modern_key(revision, password, user, "", dict["UE"]) ||
      modern_key(revision, password, owner, user, dict["OE"])
  end

  defp file_key(%{"R" => _, "O" => {:string, owner}, "U" => {:string, _}} = dict, id, password) do
    # The password of the owner opens the one of the user.
    legacy_key(dict, id, padded(password)) ||
      legacy_key(dict, id, user_password(dict, binary_part(owner, 0, 32), padded(password)))
  end

  defp modern_key(revision, password, entry, user, {:string, <<encrypted::binary-32, _::binary>>}) do
    <<hash::binary-32, check_salt::binary-8, key_salt::binary-8>> = entry

    if hash(revision, password, check_salt, user) == hash do
      key = hash(revision, password, key_salt, user)
      :crypto.crypto_one_time(:aes_256_cbc, key, <<0::128>>, encrypted, false)
    end
  end

  # These revisions are older than Unicode in passwords.
  defp padded(password) do
    bytes = :unicode.characters_to_binary(password, :utf8, :latin1)
    bytes = if is_binary(bytes), do: bytes, else: password
    binary_part(bytes <> @padding, 0, 32)
  end

  defp key_size(%{"R" => 2}), do: 5
  defp key_size(%{"Length" => length}) when is_integer(length), do: div(length, 8)
  defp key_size(dict), do: if(dict["V"] == 4, do: 16, else: 5)

  defp user_password(%{"R" => revision} = dict, owner, password) do
    rounds = if revision == 2, do: 0, else: 50
    key = password |> md5() |> repeat(rounds, &md5/1) |> binary_part(0, key_size(dict))

    if revision == 2,
      do: rc4(key, owner),
      else: Enum.reduce(19..0//-1, owner, &rc4(mixed(key, &1), &2))
  end

  defp legacy_key(%{"R" => revision, "P" => permissions} = dict, id, password) do
    {:string, owner} = dict["O"]
    {:string, user} = dict["U"]
    size = key_size(dict)
    metadata = if revision >= 4 and dict["EncryptMetadata"] == false, do: <<-1::32>>, else: ""

    first = md5([password, binary_part(owner, 0, 32), <<permissions::little-32>>, id, metadata])

    rounds = if revision == 2, do: 0, else: 50
    key = first |> repeat(rounds, &md5(binary_part(&1, 0, size))) |> binary_part(0, size)

    if check(revision, key, id) == binary_part(user, 0, if(revision == 2, do: 32, else: 16)),
      do: key
  end

  defp check(2, key, _id), do: rc4(key, @padding)

  defp check(_revision, key, id),
    do: Enum.reduce(0..19, md5([@padding, id]), &rc4(mixed(key, &1), &2))

  defp mixed(key, round), do: for(<<byte <- key>>, into: "", do: <<bxor(byte, round)>>)

  # `user` is the entry of the user, which the password of the owner is tied to.
  defp hash(5, password, salt, user), do: :crypto.hash(:sha256, [password, salt, user])

  defp hash(6, password, salt, user),
    do: harden(:crypto.hash(:sha256, [password, salt, user]), password, user, 1)

  # Algorithm 2.B of ISO 32000-2.
  defp harden(<<key::binary-16, iv::binary-16, _::binary>> = hash, password, user, round) do
    data = String.duplicate(password <> hash <> user, 64)
    data = :crypto.crypto_one_time(:aes_128_cbc, key, iv, data, true)
    <<first::128, _::binary>> = data
    hash = :crypto.hash(elem({:sha256, :sha384, :sha512}, rem(first, 3)), data)

    if round >= 64 and :binary.last(data) <= round - 32,
      do: binary_part(hash, 0, 32),
      else: harden(hash, password, user, round + 1)
  end

  defp object_key(key, number, generation, salt) do
    [key, <<number::little-24, generation::little-16>>, salt]
    |> md5()
    |> binary_part(0, min(byte_size(key) + 5, 16))
  end

  defp aes(cipher, key, <<iv::binary-16, data::binary>>) when byte_size(data) >= 16 do
    whole = byte_size(data) - rem(byte_size(data), 16)
    plain = :crypto.crypto_one_time(cipher, key, iv, binary_part(data, 0, whole), false)
    padding = :binary.last(plain)
    if padding in 1..16, do: binary_part(plain, 0, whole - padding), else: plain
  end

  defp aes(_cipher, _key, _data), do: ""

  # Some builds of OpenSSL come without RC4.
  defp rc4(key, data) do
    if :rc4 in :crypto.supports(:ciphers),
      do: :crypto.crypto_one_time(:rc4, key, data, false),
      else: raise(Undoc.Error, reason: :encrypted)
  end

  defp md5(data), do: :erlang.md5(data)

  defp repeat(value, 0, _fun), do: value
  defp repeat(value, times, fun), do: repeat(fun.(value), times - 1, fun)
end
