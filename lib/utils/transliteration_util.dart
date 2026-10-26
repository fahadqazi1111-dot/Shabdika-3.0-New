class TransliterationUtil {
  // Standalone vowels (at start of word)
  static final Map<String, String> _standaloneVowels = {
    'aa': 'आ', 'a': 'अ', 'ee': 'ई', 'e': 'ए', 'i': 'इ', 'oo': 'ऊ', 'u': 'उ',
    'ai': 'ऐ', 'o': 'ओ', 'au': 'औ', 'an': 'अं', 'ah': 'अः',
  };

  // Matras (vowels following consonants)
  static final Map<String, String> _matraVowels = {
    'aa': 'ा', 'a': '', // Implicit 'a' in Hindi consonants
    'ee': 'ी', 'i': 'ि', 'oo': 'ू', 'u': 'ु', 'e': 'े', 'ai': 'ै', 'o': 'ो', 'au': 'ौ',
  };

  static final Map<String, String> _consonants = {
    'kh': 'ख', 'gh': 'घ', 'ch': 'च', 'chh': 'छ', 'jh': 'झ', 'th': 'थ', 'dh': 'ध',
    'ph': 'फ', 'bh': 'भ', 'sh': 'श', 'shh': 'ष', 'tr': 'त्र', 'gy': 'ज्ञ',
    'Th': 'ठ', 'Dh': 'ढ', 'k': 'क', 'g': 'ग', 'j': 'ज', 't': 'त', 'd': 'द',
    'n': 'न', 'p': 'प', 'b': 'ब', 'm': 'म', 'y': 'य', 'r': 'र', 'l': 'ल',
    'v': 'व', 's': 'स', 'h': 'ह', 'T': 'ट', 'D': 'ड', 'N': 'ण',
  };

  /// Context-aware transliteration for dynamic input
  static String englishToHindi(String input) {
    if (input.isEmpty) return "";
    
    String output = "";
    String buffer = input.toLowerCase();
    
    int i = 0;
    while (i < buffer.length) {
      bool matched = false;
      
      // Try to match longest phonetic units first (3-chars, 2-chars, 1-char)
      for (int len = 3; len >= 1; len--) {
        if (i + len <= buffer.length) {
          String part = buffer.substring(i, i + len);
          
          // Check if it's a consonant
          if (_consonants.containsKey(part)) {
            String consonant = _consonants[part]!;
            i += len;
            
            // Check if a vowel follows this consonant to apply a Matra
            bool vMatched = false;
            for (int vLen = 2; vLen >= 1; vLen--) {
              if (i + vLen <= buffer.length) {
                String vPart = buffer.substring(i, i + vLen);
                if (_matraVowels.containsKey(vPart)) {
                  output += consonant + _matraVowels[vPart]!;
                  i += vLen;
                  vMatched = true;
                  break;
                }
              }
            }
            
            if (!vMatched) {
              // No vowel follows, just add the halant-less consonant (default 'a' sound)
              output += consonant;
            }
            matched = true;
            break;
          }
          
          // If at start or after a vowel/space, use standalone vowel
          if (_standaloneVowels.containsKey(part)) {
            output += _standaloneVowels[part]!;
            i += len;
            matched = true;
            break;
          }
        }
      }
      
      if (!matched) {
        output += buffer[i];
        i++;
      }
    }
    
    return output;
  }
}
