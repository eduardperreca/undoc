defmodule Undoc.Pdf.Crypt do
  @moduledoc false
  # Many encrypted PDFs open without asking for a password: the user password
  # is empty, and the encryption only restricts printing or editing. This reads
  # those. Only streams are decrypted, since no text comes from other strings.

  import Bitwise

  # What fills a password up to 32 bytes, here the whole of an empty one.
  @padding <<0x28BF4E5E4E758A4164004E56FFFA01082E2E00B6D0683E802F0CA9FE6453697A::256>>

  # The method and the key, or nil when the file isn't encrypted.
  def key(trailers, get) do
    if trailer = Enum.find(trailers, & &1["Encrypt"]) do
      dict = get.(trailer["Encrypt"]) || %{}
      dict = Map.new(dict, fn {name, value} -> {name, get.(value)} end)

      id =
        case get.(trailer["ID"]) do
          [{:string, id} | _] -> id
          _ -> ""
        end

      {method(dict, get), file_key(dict, id) || raise(Undoc.Error, reason: :encrypted)}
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

  # nil when the empty password is not the right one.
  defp file_key(%{"R" => revision, "U" => {:string, user}} = dict, _id) when revision in [5, 6] do
    <<hash::binary-32, check_salt::binary-8, key_salt::binary-8, _::binary>> = user
    {:string, <<encrypted::binary-32, _::binary>>} = dict["UE"]

    if hash(revision, check_salt) == hash do
      key = hash(revision, key_salt)
      :crypto.crypto_one_time(:aes_256_cbc, key, <<0::128>>, encrypted, false)
    end
  end

  defp file_key(%{"R" => revision, "O" => {:string, owner}, "P" => permissions} = dict, id) do
    {:string, user} = dict["U"]

    size =
      if revision == 2,
        do: 5,
        else: div(dict["Length"] || if(dict["V"] == 4, do: 128, else: 40), 8)

    metadata = if revision >= 4 and dict["EncryptMetadata"] == false, do: <<-1::32>>, else: ""

    first =
      md5([@padding, binary_part(owner, 0, 32), <<permissions::little-32>>, id, metadata])

    rounds = if revision == 2, do: 0, else: 50
    key = first |> repeat(rounds, &md5(binary_part(&1, 0, size))) |> binary_part(0, size)

    if check(revision, key, id) == binary_part(user, 0, if(revision == 2, do: 32, else: 16)),
      do: key
  end

  defp check(2, key, _id), do: rc4(key, @padding)

  defp check(_revision, key, id) do
    Enum.reduce(0..19, md5([@padding, id]), fn round, data ->
      rc4(for(<<byte <- key>>, into: "", do: <<bxor(byte, round)>>), data)
    end)
  end

  defp hash(5, salt), do: :crypto.hash(:sha256, salt)
  defp hash(6, salt), do: harden(:crypto.hash(:sha256, salt), 1)

  # Algorithm 2.B of ISO 32000-2, with the empty password left out.
  defp harden(<<key::binary-16, iv::binary-16, _::binary>> = hash, round) do
    data = :crypto.crypto_one_time(:aes_128_cbc, key, iv, String.duplicate(hash, 64), true)
    <<first::128, _::binary>> = data
    hash = :crypto.hash(elem({:sha256, :sha384, :sha512}, rem(first, 3)), data)

    if round >= 64 and :binary.last(data) <= round - 32,
      do: binary_part(hash, 0, 32),
      else: harden(hash, round + 1)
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
