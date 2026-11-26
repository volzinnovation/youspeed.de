# Survey classifier pictograms

Survey uses the national catalogue’s official PNG first, then a shared
representative or class-family icon when the class has no exact artwork.

The German `arrow:red` class uses Zeichen DE:625-20 as its representative in
Survey. The classifier output still describes the broad red-arrow family.
The pictogram does not determine the observed arrow’s actual direction,
dimensions, or exact national code.

The unmodified [Mediatus SVG](https://commons.wikimedia.org/w/index.php?curid=65179832&oldid=939023114)
and its 256 × 256 PNG live in `originals/` and `png/` respectively and are tracked
in the official artwork manifest. The [BMV catalogue](https://www.bmv.de/SharedDocs/DE/Anlage/Gesetze/Gesetze-20/zwoelfte-allgemeine-vwv-zur-aenderung-vwv-stvo.pdf?__blob=publicationFile)
identifies DE:625-20 as the right-pointing 500 × 500 mm curve board.

`survey-class-artwork.json` maps remaining classes to original Survey
illustrations in `class-icons/`. Both Survey apps use the same files.
