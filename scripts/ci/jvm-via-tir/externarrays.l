//! externarrays.l - `impl` members of host interfaces that return an array, lowered from TIR on the JVM (docs/70 phase 4b part 22, D1422):
//! the body is the Lyric slice (a boxed `Object[]`) and every way out converts it to the host's `byte[]` or `X509Certificate[]`.
package ExternArraysViaTir

import Std.Core
import Std.Console as Console

extern type JKey = "java.security.Key"
extern type JX509Certificate = "java.security.cert.X509Certificate"
extern type JX509TrustManager = "javax.net.ssl.X509TrustManager"

record KeyBytes {
  tag: Int
}

impl JKey for KeyBytes {
  func getAlgorithm(): String {
    "NONE"
  }

  func getFormat(): String {
    "RAW"
  }

  func getEncoded(): slice[Byte] {
    if self.tag > 5 {
      return [9.toByte()]
    }
    [1.toByte(), 2.toByte(), 3.toByte()]
  }
}

record NoIssuers {
  tag: Int
}

impl JX509TrustManager for NoIssuers {
  func checkClientTrusted(chain: in slice[JX509Certificate], authType: in String): Unit {
    ()
  }

  func checkServerTrusted(chain: in slice[JX509Certificate], authType: in String): Unit {
    ()
  }

  func getAcceptedIssuers(): slice[JX509Certificate] {
    []
  }
}

func main(): Unit {
  val k = KeyBytes(tag = 1)
  val e = k.getEncoded()
  Console.println(toString(e.length) + ":" + toString(e[2].toInt()))
  val k2 = KeyBytes(tag = 7)
  Console.println(toString(k2.getEncoded().length))
  val t = NoIssuers(tag = 3)
  Console.println(toString(t.getAcceptedIssuers().length))
}
