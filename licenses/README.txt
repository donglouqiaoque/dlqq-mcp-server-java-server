License files bundled with dlqq-mcp-server
==========================================

This directory holds license texts for third-party components whose own jar
or package does not embed a complete license text. For the authoritative
component-to-license mapping see ../THIRD-PARTY-NOTICES.txt.

Files
-----

APACHE-2.0.txt          Apache License 2.0 (full text, with appendix)
APACHE-NOTICE.txt       NOTICE files of Apache components
MIT.txt                 MIT License, with per-component copyright notices
BSD-3-CLAUSE.txt        BSD 3-Clause License
BSD-2-CLAUSE.txt        BSD 2-Clause License
0BSD.txt                BSD Zero Clause License
CPL-1.0.txt             Common Public License 1.0
LGPL-2.1.txt            GNU Lesser General Public License 2.1
PYTHON-BUNDLED-LIBS.txt Third-party native libraries inside the CPython
                        runtime (OpenSSL, libffi, SQLite, zlib, expat,
                        mpdecimal, bzip2, liblzma, zstd, Unicode, CRT)

Component mapping
-----------------

Apache-2.0
  Batik 1.20, POI 6.0.0, PDFBox 3.0.8, XMLBeans 5.4.1, Log4j API 2.26.1,
  XmlGraphics Commons 2.12, Commons Codec/Collections4/Compress/IO/Lang3/
  Logging/Math3, FlatLaf 3.8, Gson 2.15.0, java-diff-utils 4.18,
  zip4j 2.11.6, SparseBitSet 1.3, error_prone_annotations 2.50.0,
  xml-apis-ext 1.3.04
  -> APACHE-2.0.txt + APACHE-NOTICE.txt

Apache-2.0 + SAX + W3C
  xml-apis 1.4.01  -> APACHE-2.0.txt (SAX / W3C texts at the upstream URLs
  listed in THIRD-PARTY-NOTICES.txt)

BSD-3-Clause
  TwelveMonkeys ImageIO 3.15.3, curvesapi 1.08, native Zstandard inside
  zstd-jni  -> BSD-3-CLAUSE.txt

BSD-2-Clause
  zstd-jni 1.5.7-29 JNI bindings  -> BSD-2-CLAUSE.txt

0BSD
  XZ for Java 1.12  -> 0BSD.txt

MIT
  SLF4J 2.0.20, usb4java 1.3.0, libusb4java 1.3.0,
  bleak 3.1.0, pip 26.2.2, winrt-runtime, winrt-Windows.*,
  ttkbootstrap 2.2.7 (MIT portion)  -> MIT.txt

CPL-1.0
  javax.usb usb-api 1.0.2  -> CPL-1.0.txt

LGPL-2.1
  native libusb inside the libusb4java jars  -> LGPL-2.1.txt
  (jSerialComm and JNA are dual licensed; this project uses Apache-2.0)

Notes
-----

- Some jars already embed their own LICENSE / NOTICE under META-INF
  (for example POI, SLF4J, JNA). Those embedded copies remain authoritative
  for their component; the files here are a consolidated reference and cover
  components whose jars embed nothing.
- The bundled JDK ships its own license material under ..\java\legal\.
- The bundled Python runtime ships its own license material under
  ..\python\licenses\ and ..\python\LICENSE.txt.
