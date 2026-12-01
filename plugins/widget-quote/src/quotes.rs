#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Collection {
    Curated,
    Custom,
    Both,
    Story,
    Feed,
    Imported,
    All,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct QuoteEntry {
    pub text: String,
    pub author: Option<String>,
    pub source: Option<String>,
    pub source_url: Option<String>,
}

struct CuratedQuote {
    text: &'static str,
    author: &'static str,
    source: &'static str,
}

const CURATED: &[CuratedQuote] = &[
    CuratedQuote {
        text: "The universe is transformation; life is opinion.",
        author: "Marcus Aurelius",
        source: "Meditations, Book IV",
    },
    CuratedQuote {
        text: "Very little is needed to make a happy life; it is all within yourself, in your way of thinking.",
        author: "Marcus Aurelius",
        source: "Meditations, Book VII",
    },
    CuratedQuote {
        text: "While we are postponing, life speeds by.",
        author: "Seneca",
        source: "Moral Letters to Lucilius",
    },
    CuratedQuote {
        text: "It is not that we have a short time to live, but that we waste a lot of it.",
        author: "Seneca",
        source: "On the Shortness of Life",
    },
    CuratedQuote {
        text: "Men are disturbed not by things, but by the views which they take of them.",
        author: "Epictetus",
        source: "Enchiridion",
    },
    CuratedQuote {
        text: "Nature always wears the colors of the spirit.",
        author: "Ralph Waldo Emerson",
        source: "Nature (1836)",
    },
    CuratedQuote {
        text: "Nothing can bring you peace but yourself.",
        author: "Ralph Waldo Emerson",
        source: "Self-Reliance (1841)",
    },
    CuratedQuote {
        text: "It is not what you look at that matters, it is what you see.",
        author: "Henry David Thoreau",
        source: "Journal (1851)",
    },
    CuratedQuote {
        text: "Knowing others is intelligence; knowing yourself is true wisdom.",
        author: "Laozi",
        source: "Tao Te Ching",
    },
    CuratedQuote {
        text: "To know what you know and what you do not know, that is true knowledge.",
        author: "Confucius",
        source: "Analects",
    },
    CuratedQuote {
        text: "The greatest thing in the world is to know how to belong to oneself.",
        author: "Michel de Montaigne",
        source: "Essays",
    },
    CuratedQuote {
        text: "A wise man will make more opportunities than he finds.",
        author: "Francis Bacon",
        source: "Essays",
    },
    CuratedQuote {
        text: "Well begun is half done.",
        author: "Aristotle",
        source: "Politics",
    },
    CuratedQuote {
        text: "Character is destiny.",
        author: "Heraclitus",
        source: "Fragments",
    },
    CuratedQuote {
        text: "Every day is a journey, and the journey itself is home.",
        author: "Matsuo Basho",
        source: "Oku no Hosomichi",
    },
    CuratedQuote {
        text: "In every walk with Nature one receives far more than he seeks.",
        author: "John Muir",
        source: "Steep Trails",
    },
];

pub fn curated_quotes() -> Vec<QuoteEntry> {
    CURATED
        .iter()
        .map(|entry| QuoteEntry {
            text: entry.text.into(),
            author: Some(entry.author.into()),
            source: Some(entry.source.into()),
            source_url: None,
        })
        .collect()
}

/// Parses multiline user quotes of the form `Quote — Author | Source` (one per line).
pub fn parse_custom_quotes(raw: &str) -> Vec<QuoteEntry> {
    raw.lines().filter_map(parse_line).collect()
}

fn parse_line(line: &str) -> Option<QuoteEntry> {
    let trimmed = line.trim();
    if trimmed.is_empty() {
        return None;
    }

    let split = trimmed
        .split_once('—')
        .or_else(|| trimmed.split_once('–'))
        .or_else(|| trimmed.split_once(" -- "));

    let Some((quote_part, meta_part)) = split else {
        return Some(QuoteEntry {
            text: trimmed.into(),
            author: None,
            source: None,
            source_url: None,
        });
    };

    let text = quote_part.trim();
    if text.is_empty() {
        return None;
    }

    let (author, source) = match meta_part.split_once('|') {
        Some((author_part, source_part)) => (non_empty(author_part), non_empty(source_part)),
        None => (non_empty(meta_part), None),
    };

    Some(QuoteEntry {
        text: text.into(),
        author,
        source,
        source_url: None,
    })
}

fn non_empty(value: &str) -> Option<String> {
    let trimmed = value.trim();
    (!trimmed.is_empty()).then(|| trimmed.into())
}

pub fn build_pool(collection: Collection, custom_quotes: &str) -> Vec<QuoteEntry> {
    match collection {
        Collection::Curated => curated_quotes(),
        Collection::Custom => parse_custom_quotes(custom_quotes),
        Collection::Both | Collection::All => {
            let mut entries = curated_quotes();
            entries.extend(parse_custom_quotes(custom_quotes));
            entries
        }
        Collection::Story | Collection::Feed | Collection::Imported => Vec::new(),
    }
}

pub fn pick_quote<'a>(
    pool: &'a [QuoteEntry],
    instance_id: &str,
    bucket: u64,
    refresh_nonce: u64,
) -> &'a QuoteEntry {
    let mut hash = 0xcbf2_9ce4_8422_2325_u64;
    for byte in instance_id.as_bytes() {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(0x0100_0000_01b3);
    }
    let index = hash.wrapping_add(bucket).wrapping_add(refresh_nonce) as usize % pool.len();
    &pool[index]
}
