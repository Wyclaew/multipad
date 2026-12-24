// MultiPad Extension Popup Controller
// MultiPad v1.6.1

const EFF_WORDLIST = [
  'account', 'accurate', 'achieve', 'acoustic', 'acquire', 'action', 'active',
  'actor', 'adapt', 'addition', 'address', 'adjust', 'admit', 'adult', 'advance',
  'advice', 'aerobic', 'affair', 'afford', 'afraid', 'agent', 'agree', 'ahead',
  'airport', 'album', 'alert', 'alien', 'alligator', 'alpha', 'alpine', 'aluminum',
  'always', 'amazing', 'amber', 'ambition', 'amount', 'amuse', 'anchor', 'ancient',
  'angel', 'anger', 'animal', 'ankle', 'annual', 'answer', 'antenna', 'antique',
  'anxiety', 'anybody', 'apart', 'apology', 'appear', 'apple', 'approve', 'apron',
  'arcade', 'arch', 'arctic', 'area', 'arena', 'argue', 'armadillo', 'armor',
  'army', 'around', 'arrange', 'arrest', 'arrive', 'arrow', 'artist', 'artwork',
  'aspect', 'assault', 'asset', 'assist', 'assume', 'athlete', 'atlas', 'atom',
  'attack', 'attend', 'attitude', 'attract', 'auction', 'audit', 'august', 'aunt',
  'author', 'auto', 'autumn', 'average', 'avocado', 'avoid', 'awake', 'aware',
  'awesome', 'awful', 'awkward', 'axis', 'baby', 'bachelor', 'bacon', 'badge',
  'bagel', 'baggage', 'baker', 'balance', 'balcony', 'ball', 'bamboo', 'banana',
  'banner', 'barber', 'bargain', 'barrel', 'barrier', 'baseball', 'basic', 'basket',
  'battery', 'battle', 'beach', 'beacon', 'beak', 'beam', 'bean', 'beauty',
  'because', 'become', 'beef', 'before', 'begin', 'behave', 'behind', 'believe',
  'belong', 'bench', 'benefit', 'best', 'betray', 'better', 'between', 'beyond',
  'bicycle', 'bid', 'bike', 'bind', 'biology', 'bird', 'birth', 'bitter',
  'black', 'blade', 'blame', 'blanket', 'blast', 'bleak', 'bless', 'blind',
  'blood', 'blossom', 'blouse', 'blue', 'blur', 'blush', 'board', 'boat',
  'body', 'boil', 'bomb', 'bone', 'bonus', 'book', 'boost', 'border',
  'boring', 'borrow', 'boss', 'bottom', 'bounce', 'box', 'boy', 'bracket',
  'brain', 'brand', 'brass', 'brave', 'bread', 'breeze', 'brick', 'bridge',
  'brief', 'bright', 'bring', 'brisk', 'broccoli', 'broken', 'bronze', 'broom',
  'brother', 'brown', 'brush', 'bubble', 'buddy', 'budget', 'buffalo', 'build',
  'bulb', 'bulk', 'bullet', 'bundle', 'bunker', 'burden', 'burger', 'burst',
  'bus', 'business', 'busy', 'butter', 'buyer', 'buzz', 'cabbage', 'cabin',
  'cable', 'cactus', 'cage', 'cake', 'call', 'calm', 'camera', 'camp',
  'canal', 'cancel', 'candy', 'cannon', 'canoe', 'canvas', 'canyon', 'capable',
  'capital', 'captain', 'car', 'carbon', 'card', 'cargo', 'carpet', 'carry',
  'cart', 'case', 'cash', 'casino', 'castle', 'casual', 'cat', 'catalog',
  'catch', 'category', 'cattle', 'cause', 'caution', 'cave', 'ceiling', 'celery',
  'cement', 'census', 'century', 'cereal', 'certain', 'chair', 'chalk', 'champion',
  'change', 'chaos', 'chapter', 'charge', 'chase', 'chat', 'cheap', 'check',
  'cheese', 'chef', 'cherry', 'chest', 'chicken', 'chief', 'child', 'chimney',
  'choice', 'choose', 'chronic', 'chuckle', 'chunk', 'churn', 'cigar', 'cinnamon',
  'circle', 'citizen', 'city', 'civil', 'claim', 'clap', 'clarify', 'claw',
  'clay', 'clean', 'clerk', 'clever', 'click', 'client', 'cliff', 'climb',
  'clinic', 'clip', 'clock', 'clog', 'close', 'cloth', 'cloud', 'clown',
  'club', 'clump', 'cluster', 'clutch', 'coach', 'coast', 'coconut', 'code',
  'coffee', 'coil', 'coin', 'collect', 'color', 'column', 'combine', 'come',
  'comfort', 'comic', 'common', 'company', 'concert', 'conduct', 'confirm', 'congress',
  'connect', 'consider', 'control', 'convince', 'cook', 'cool', 'copper', 'copy',
  'coral', 'core', 'corn', 'correct', 'cost', 'cotton', 'couch', 'country',
  'couple', 'course', 'cousin', 'cover', 'coyote', 'crack', 'cradle', 'craft',
  'cram', 'crane', 'crash', 'crater', 'crawl', 'crazy', 'cream', 'credit',
  'creek', 'crew', 'cricket', 'crime', 'crisp', 'critic', 'crop', 'cross',
  'crouch', 'crowd', 'crucial', 'cruel', 'cruise', 'crumble', 'crunch', 'crush',
  'cry', 'crystal', 'cube', 'culture', 'cup', 'curious', 'curly', 'current',
  'curtain', 'curve', 'cushion', 'custom', 'cute', 'cycle', 'dad', 'damage',
  'damp', 'dance', 'danger', 'daring', 'dash', 'daughter', 'dawn', 'day',
  'deal', 'debate', 'debris', 'decade', 'december', 'decide', 'decline', 'decorate',
  'decrease', 'deer', 'defense', 'define', 'defy', 'degree', 'delay', 'deliver',
  'demand', 'demise', 'denial', 'dentist', 'deny', 'depart', 'depend', 'deposit',
  'depth', 'deputy', 'derive', 'describe', 'desert', 'design', 'desk', 'despair',
  'destroy', 'detail', 'detect', 'develop', 'device', 'devote', 'diagram', 'dial',
  'diamond', 'diary', 'dice', 'diesel', 'diet', 'differ', 'digital', 'dignity',
  'dilemma', 'dinner', 'dinosaur', 'direct', 'dirt', 'disagree', 'discover', 'disease',
  'dish', 'dismiss', 'disorder', 'display', 'distance', 'divert', 'divide', 'divorce',
  'dizzy', 'doctor', 'document', 'dog', 'doll', 'dolphin', 'domain', 'donate',
  'donkey', 'donor', 'door', 'dose', 'double', 'dove', 'draft', 'dragon',
  'drain', 'drama', 'drastic', 'draw', 'dream', 'dress', 'drift', 'drill',
  'drink', 'drip', 'drive', 'drop', 'drum', 'dry', 'duck', 'dumb',
  'dune', 'during', 'dust', 'dutch', 'duty', 'dwarf', 'dynamic', 'eager',
  'eagle', 'early', 'earn', 'earth', 'easily', 'east', 'easy', 'echo',
  'ecology', 'economy', 'edge', 'edit', 'educate', 'effort', 'egg', 'eight',
  'either', 'elbow', 'elder', 'electric', 'elegant', 'element', 'elephant', 'elevator',
  'elite', 'embark', 'embody', 'embrace', 'emerge', 'emotion', 'employ', 'empower',
  'empty', 'enable', 'enact', 'end', 'endless', 'endorse', 'enemy', 'energy',
  'enforce', 'engage', 'engine', 'enhance', 'enjoy', 'enlist', 'enough', 'enrich',
  'enroll', 'ensure', 'enter', 'entire', 'entry', 'envelope', 'episode', 'equal',
  'equip', 'era', 'erase', 'erode', 'erosion', 'error', 'erupt', 'escape',
  'essay', 'essence', 'estate', 'eternal', 'ethics', 'evidence', 'evil', 'evoke',
  'evolve', 'exact', 'example', 'excess', 'exchange', 'excite', 'exclude', 'excuse',
  'execute', 'exercise', 'exhaust', 'exhibit', 'exile', 'exist', 'exit', 'exotic',
  'expand', 'expect', 'expire', 'explain', 'expose', 'express', 'extend', 'extra',
  'eye', 'eyebrow', 'fabric', 'face', 'faculty', 'fade', 'faint', 'faith',
  'fall', 'false', 'fame', 'family', 'famous', 'fan', 'fancy', 'fantasy',
  'farm', 'fashion', 'fat', 'fatal', 'father', 'fatigue', 'fault', 'favorite',
  'feature', 'february', 'federal', 'fee', 'feed', 'feel', 'female', 'fence',
  'festival', 'fetch', 'fever', 'few', 'fiber', 'fiction', 'field', 'figure',
  'file', 'film', 'filter', 'final', 'find', 'fine', 'finger', 'finish',
  'fire', 'firm', 'first', 'fiscal', 'fish', 'fit', 'fitness', 'fix',
  'flag', 'flame', 'flash', 'flat', 'flavor', 'flee', 'flight', 'flip',
  'float', 'flock', 'floor', 'flower', 'fluid', 'flush', 'fly', 'foam',
  'focus', 'fog', 'foil', 'fold', 'follow', 'food', 'foot', 'force',
  'forest', 'forget', 'fork', 'fortune', 'forum', 'forward', 'fossil', 'foster',
  'found', 'fox', 'fragile', 'frame', 'frequent', 'fresh', 'friend', 'fringe',
  'frog', 'front', 'frost', 'frown', 'frozen', 'fruit', 'fuel', 'fun',
  'funny', 'furnace', 'fury', 'future', 'gadget', 'gain', 'galaxy', 'gallery',
  'game', 'gap', 'garage', 'garbage', 'garden', 'garlic', 'garment', 'gas',
  'gasp', 'gate', 'gather', 'gauge', 'gaze', 'general', 'genius', 'genre',
  'gentle', 'genuine', 'gesture', 'ghost', 'giant', 'gift', 'giggle', 'ginger',
  'giraffe', 'girl', 'give', 'glad', 'glance', 'glare', 'glass', 'glide',
  'glimpse', 'globe', 'gloom', 'glory', 'glove', 'glow', 'glue', 'goat',
  'goddess', 'gold', 'good', 'goose', 'gorilla', 'gospel', 'gossip', 'govern',
  'gown', 'grab', 'grace', 'grain', 'grant', 'grape', 'grass', 'gravity',
  'great', 'green', 'grid', 'grief', 'grit', 'grocery', 'group', 'grow',
  'grunt', 'guard', 'guess', 'guide', 'guilt', 'guitar', 'gun', 'gym',
  'habit', 'hair', 'half', 'hammer', 'hamster', 'hand', 'happy', 'harbor',
  'hard', 'harsh', 'harvest', 'hat', 'have', 'hawk', 'hazard', 'head',
  'health', 'heart', 'heavy', 'hedgehog', 'height', 'hello', 'helmet', 'help',
  'hen', 'hero', 'hidden', 'high', 'hill', 'hint', 'hip', 'hire',
  'history', 'hobby', 'hockey', 'hold', 'hole', 'holiday', 'hollow', 'home',
  'honey', 'hood', 'hope', 'horn', 'horror', 'horse', 'hospital', 'host',
  'hotel', 'hour', 'hover', 'hub', 'huge', 'human', 'humble', 'humor',
  'hundred', 'hungry', 'hunt', 'hurdle', 'hurry', 'hurt', 'husband', 'hybrid',
  'ice', 'icon', 'idea', 'identify', 'idle', 'ignore', 'illness', 'image',
  'imitate', 'immense', 'immune', 'impact', 'impose', 'improve', 'impulse', 'inch',
  'include', 'income', 'increase', 'index', 'indicate', 'indoor', 'industry', 'infant',
  'inflict', 'inform', 'initial', 'inject', 'injury', 'inmate', 'inner', 'innocent',
  'input', 'inquiry', 'insane', 'insect', 'inside', 'inspire', 'install', 'intact',
  'interest', 'into', 'invest', 'invite', 'involve', 'iron', 'island', 'isolate',
  'issue', 'item', 'ivory', 'jacket', 'jaguar', 'jar', 'jazz', 'jealous',
  'jeans', 'jelly', 'jewel', 'job', 'join', 'joke', 'journey', 'joy',
  'judge', 'juice', 'jump', 'jungle', 'junior', 'junk', 'just', 'kangaroo',
  'keen', 'keep', 'ketchup', 'key', 'kick', 'kid', 'kidney', 'kind',
  'kingdom', 'kiss', 'kit', 'kitchen', 'kite', 'kitten', 'kiwi', 'knee',
  'knife', 'knock', 'know', 'lab', 'label', 'labor', 'ladder', 'lady',
  'lake', 'lamp', 'language', 'laptop', 'large', 'later', 'latin', 'laugh',
  'laundry', 'lava', 'law', 'lawn', 'lawsuit', 'layer', 'lazy', 'leader',
  'leaf', 'learn', 'leave', 'lecture', 'left', 'leg', 'legal', 'legend',
  'leisure', 'lemon', 'lend', 'length', 'lens', 'leopard', 'lesson', 'letter',
  'level', 'liar', 'liberty', 'library', 'license', 'life', 'lift', 'light',
  'like', 'limb', 'limit', 'link', 'lion', 'liquid', 'list', 'little',
  'live', 'lizard', 'load', 'loan', 'lobster', 'local', 'lock', 'logic',
  'lonely', 'long', 'loop', 'lottery', 'loud', 'lounge', 'love', 'loyal',
  'lucky', 'luggage', 'lumber', 'lunar', 'lunch', 'luxury', 'lyrics', 'machine',
  'mad', 'magic', 'magnet', 'maid', 'mail', 'main', 'major', 'make',
  'mammal', 'man', 'manage', 'mandate', 'mango', 'mansion', 'manual', 'maple',
  'marble', 'march', 'margin', 'marine', 'market', 'marriage', 'mask', 'mass',
  'master', 'match', 'material', 'math', 'matrix', 'matter', 'maximum', 'maze',
  'meadow', 'mean', 'measure', 'meat', 'mechanic', 'medal', 'media', 'melody',
  'melt', 'member', 'memory', 'mention', 'menu', 'mercy', 'merge', 'merit',
  'merry', 'mesh', 'message', 'metal', 'method', 'middle', 'midnight', 'milk',
  'million', 'mimic', 'mind', 'minimum', 'minor', 'minute', 'miracle', 'mirror',
  'misery', 'miss', 'mistake', 'mix', 'mixed', 'mixture', 'mobile', 'model',
  'modify', 'mom', 'moment', 'monitor', 'monkey', 'monster', 'month', 'moon',
  'moral', 'more', 'morning', 'mosquito', 'mother', 'motion', 'motor', 'mountain',
  'mouse', 'move', 'movie', 'much', 'muffin', 'mule', 'multiply', 'muscle',
  'museum', 'mushroom', 'music', 'must', 'mutual', 'myself', 'mystery', 'myth',
  'naive', 'name', 'napkin', 'narrow', 'nasty', 'nation', 'nature', 'near',
  'neck', 'need', 'negative', 'neglect', 'neither', 'nephew', 'nerve', 'nest',
  'net', 'network', 'neutral', 'never', 'news', 'next', 'nice', 'night',
  'noble', 'noise', 'nominee', 'noodle', 'normal', 'north', 'nose', 'notable',
  'note', 'nothing', 'notice', 'novel', 'now', 'nuclear', 'number', 'nurse',
  'nut', 'oak', 'obey', 'object', 'oblige', 'obscure', 'observe', 'obtain',
  'obvious', 'occur', 'ocean', 'october', 'odor', 'off', 'offer', 'office',
  'often', 'oil', 'okay', 'old', 'olive', 'olympic', 'omit', 'once',
  'one', 'onion', 'online', 'only', 'open', 'opera', 'opinion', 'oppose',
  'option', 'orange', 'orbit', 'orchard', 'order', 'ordinary', 'organ', 'orient',
  'original', 'orphan', 'ostrich', 'other', 'outdoor', 'outer', 'output', 'outside',
  'oval', 'oven', 'over', 'own', 'owner', 'oxygen', 'oyster', 'ozone',
  'pact', 'paddle', 'page', 'pair', 'palace', 'palm', 'panda', 'panel',
  'panic', 'panther', 'paper', 'parade', 'parent', 'park', 'parrot', 'party',
  'pass', 'patch', 'path', 'patient', 'patrol', 'pattern', 'pause', 'pave',
  'payment', 'peace', 'peanut', 'pear', 'peasant', 'pelican', 'pen', 'penalty',
  'pencil', 'people', 'pepper', 'perfect', 'permit', 'person', 'pet', 'phone',
  'photo', 'phrase', 'physical', 'piano', 'picnic', 'picture', 'piece', 'pig',
  'pigeon', 'pill', 'pilot', 'pin', 'pine', 'pipe', 'pistol', 'pitch',
  'pizza', 'place', 'planet', 'plastic', 'plate', 'play', 'please', 'pledge',
  'pluck', 'plug', 'plunge', 'poem', 'poet', 'point', 'polar', 'pole',
  'police', 'pond', 'pony', 'pool', 'popular', 'portion', 'position', 'possible',
  'post', 'potato', 'pottery', 'poverty', 'powder', 'power', 'practice', 'praise',
  'predict', 'prefer', 'prepare', 'present', 'pretty', 'prevent', 'price', 'pride',
  'primary', 'print', 'priority', 'prison', 'private', 'prize', 'problem', 'process',
  'produce', 'profit', 'program', 'project', 'promote', 'proof', 'property', 'prosper',
  'protect', 'proud', 'provide', 'public', 'pudding', 'pull', 'pulp', 'pulse',
  'pumpkin', 'punch', 'pupil', 'puppy', 'purchase', 'purity', 'purpose', 'purse',
  'push', 'put', 'puzzle', 'pyramid', 'quality', 'quantum', 'quarter', 'question',
  'quick', 'quit', 'quiz', 'quote', 'rabbit', 'raccoon', 'race', 'rack',
  'radar', 'radio', 'rail', 'rain', 'raise', 'rally', 'ramp', 'ranch',
  'random', 'range', 'rapid', 'rare', 'rate', 'rather', 'raven', 'raw',
  'razor', 'ready', 'real', 'reason', 'rebel', 'rebuild', 'recall', 'receive',
  'recipe', 'record', 'recycle', 'reduce', 'reflect', 'reform', 'refuse', 'region',
  'regret', 'regular', 'reject', 'relax', 'release', 'relief', 'rely', 'remain',
  'remember', 'remind', 'remove', 'render', 'renew', 'rent', 'reopen', 'repair',
  'repeat', 'replace', 'report', 'require', 'rescue', 'resemble', 'resist', 'resource',
  'response', 'result', 'retire', 'retreat', 'return', 'reunion', 'reveal', 'review',
  'reward', 'rhythm', 'rib', 'ribbon', 'rice', 'rich', 'ride', 'ridge',
  'rifle', 'right', 'rigid', 'ring', 'riot', 'ripple', 'risk', 'ritual',
  'rival', 'river', 'road', 'roast', 'robot', 'robust', 'rocket', 'romance',
  'roof', 'rookie', 'room', 'rose', 'rotate', 'rough', 'round', 'route',
  'royal', 'rubber', 'rude', 'rug', 'rule', 'run', 'runway', 'rural',
  'sad', 'saddle', 'sadness', 'safe', 'sail', 'salad', 'salmon', 'salon',
  'salt', 'salute', 'same', 'sample', 'sand', 'satisfy', 'satoshi', 'sauce',
  'sausage', 'save', 'say', 'scale', 'scan', 'scare', 'scatter', 'scene',
  'scheme', 'school', 'science', 'scissors', 'scooter', 'scope', 'score', 'scramble',
  'scream', 'screen', 'script', 'scrub', 'sea', 'search', 'season', 'seat',
  'second', 'secret', 'section', 'security', 'seed', 'seek', 'segment', 'select',
  'sell', 'seminar', 'senior', 'sense', 'sentence', 'series', 'service', 'session',
  'settle', 'setup', 'seven', 'shadow', 'shaft', 'shallow', 'share', 'shed',
  'shell', 'sheriff', 'shield', 'shift', 'shine', 'ship', 'shiver', 'shock',
  'shoe', 'shoot', 'shop', 'short', 'shoulder', 'shove', 'shrimp', 'shrug',
  'shuffle', 'shy', 'sibling', 'sick', 'side', 'siege', 'sight', 'sign',
  'silent', 'silk', 'silly', 'silver', 'similar', 'simple', 'since', 'sing',
  'siren', 'sister', 'situate', 'six', 'size', 'skate', 'sketch', 'ski',
  'skill', 'skin', 'skirt', 'skull', 'slab', 'slam', 'sleep', 'slender',
  'slice', 'slide', 'slight', 'slim', 'slogan', 'slot', 'slow', 'slush',
  'small', 'smart', 'smile', 'smoke', 'smooth', 'snack', 'snake', 'snap',
  'sniff', 'snow', 'soap', 'soccer', 'social', 'sock', 'soda', 'soft',
  'solar', 'soldier', 'solid', 'solution', 'solve', 'someone', 'song', 'soon',
  'sorry', 'sort', 'soul', 'sound', 'soup', 'source', 'south', 'space',
  'spare', 'spatial', 'spawn', 'speak', 'special', 'speed', 'spell', 'spend',
  'sphere', 'spice', 'spider', 'spike', 'spin', 'spirit', 'split', 'spoil',
  'sponsor', 'spoon', 'sport', 'spot', 'spray', 'spread', 'spring', 'spy',
  'square', 'squeeze', 'squirrel', 'stable', 'stadium', 'staff', 'stage', 'stair',
  'stamp', 'stand', 'start', 'state', 'stay', 'steak', 'steel', 'stem',
  'step', 'stereo', 'stick', 'still', 'sting', 'stock', 'stomach', 'stone',
  'stool', 'story', 'stove', 'strategy', 'street', 'strike', 'strong', 'struggle',
  'student', 'stuff', 'stumble', 'style', 'subject', 'submit', 'subway', 'success',
  'such', 'sudden', 'suffer', 'sugar', 'suggest', 'suit', 'summer', 'sun',
  'sunny', 'sunset', 'super', 'supply', 'supreme', 'sure', 'surface', 'surge',
  'surprise', 'surround', 'survey', 'suspect', 'sustain', 'swallow', 'swamp', 'swap',
  'swarm', 'swear', 'sweet', 'swift', 'swim', 'swing', 'switch', 'sword',
  'symbol', 'symptom', 'syrup', 'system', 'table', 'tackle', 'tag', 'tail',
  'talent', 'talk', 'tank', 'tape', 'target', 'task', 'taste', 'tattoo',
  'taxi', 'teach', 'team', 'tell', 'ten', 'tenant', 'tennis', 'tent',
  'term', 'test', 'text', 'thank', 'that', 'theme', 'then', 'theory',
  'there', 'they', 'thing', 'this', 'thought', 'three', 'thrive', 'throw',
  'thumb', 'thunder', 'ticket', 'tide', 'tiger', 'tilt', 'timber', 'time',
  'tiny', 'tip', 'tired', 'tissue', 'title', 'toast', 'tobacco', 'today',
  'toddler', 'toe', 'together', 'toilet', 'token', 'tomato', 'tomorrow', 'tone',
  'tongue', 'tonight', 'tool', 'tooth', 'top', 'topic', 'topple', 'torch',
  'tornado', 'tortoise', 'toss', 'total', 'tourist', 'toward', 'tower', 'town',
  'toy', 'track', 'trade', 'traffic', 'tragic', 'train', 'transfer', 'trap',
  'trash', 'travel', 'tray', 'treat', 'tree', 'trend', 'trial', 'tribe',
  'trick', 'trigger', 'trim', 'trip', 'trophy', 'trouble', 'truck', 'true',
  'truly', 'trumpet', 'trust', 'truth', 'try', 'tube', 'tuition', 'tumble',
  'tuna', 'tunnel', 'turkey', 'turn', 'turtle', 'twelve', 'twenty', 'twice',
  'twin', 'twist', 'two', 'type', 'typical', 'ugly', 'umbrella', 'unable',
  'unaware', 'uncle', 'uncover', 'under', 'undo', 'unfair', 'unfold', 'unhappy',
  'uniform', 'unique', 'unit', 'universe', 'unknown', 'unlock', 'until', 'unusual',
  'unveil', 'update', 'upgrade', 'uphold', 'upon', 'upper', 'upset', 'urban',
  'urge', 'usage', 'use', 'used', 'useful', 'useless', 'usual', 'utility',
  'vacant', 'vacuum', 'vague', 'valid', 'valley', 'valve', 'van', 'vanish',
  'vapor', 'various', 'vast', 'vault', 'vehicle', 'velvet', 'vendor', 'venture',
  'venue', 'verb', 'verify', 'version', 'very', 'vessel', 'veteran', 'viable',
  'vibrant', 'vicious', 'victory', 'video', 'view', 'village', 'vintage', 'violin',
  'virtual', 'virus', 'visa', 'visit', 'visual', 'vital', 'vivid', 'vocal',
  'voice', 'void', 'volcano', 'volume', 'vote', 'voyage', 'wage', 'wagon',
  'wait', 'walk', 'wall', 'walnut', 'want', 'warfare', 'warm', 'warrior',
  'wash', 'wasp', 'waste', 'water', 'wave', 'way', 'wealth', 'weapon',
  'wear', 'weasel', 'weather', 'web', 'wedding', 'week', 'weird', 'welcome',
  'west', 'wet', 'whale', 'what', 'wheat', 'wheel', 'when', 'where',
  'whip', 'whisper', 'wide', 'width', 'wife', 'wild', 'will', 'win',
  'window', 'wine', 'wing', 'wink', 'winner', 'winter', 'wire', 'wisdom',
  'wise', 'wish', 'witness', 'wolf', 'woman', 'wonder', 'wood', 'wool',
  'word', 'work', 'world', 'worry', 'worth', 'wrap', 'wreck', 'wrestle',
  'wrist', 'write', 'wrong', 'yard', 'year', 'yellow', 'you', 'young',
  'youth', 'zebra', 'zero', 'zone', 'zoo'
];

function getSecureRandomInt(max, rng = null) {
  if (max <= 1) return 0;
  const cryptoObj = rng || (typeof crypto !== 'undefined' ? crypto : null);
  if (!cryptoObj || !cryptoObj.getRandomValues) {
    throw new Error('Secure RNG unavailable');
  }
  const range = 0x100000000;
  const limit = range - (range % max);
  const array = new Uint32Array(1);
  let value;
  do {
    cryptoObj.getRandomValues(array);
    value = array[0];
  } while (value >= limit);
  return value % max;
}

function generatePasswordString(length, pool, requiredSets, rng = null) {
  if (!pool || pool.length === 0) return '';
  const chars = [];

  // Ensure at least one character from each required set
  for (const set of requiredSets) {
    if (set.length > 0 && chars.length < length) {
      chars.push(set[getSecureRandomInt(set.length, rng)]);
    }
  }

  while (chars.length < length) {
    chars.push(pool[getSecureRandomInt(pool.length, rng)]);
  }

  // Fisher-Yates shuffle
  for (let i = chars.length - 1; i > 0; i--) {
    const j = getSecureRandomInt(i + 1, rng);
    const tmp = chars[i];
    chars[i] = chars[j];
    chars[j] = tmp;
  }

  return chars.join('');
}

function generatePassphraseString(wordCount, separator, capitalize, addNumber, rng = null) {
  const chosenWords = [];
  for (let i = 0; i < wordCount; i++) {
    let word = EFF_WORDLIST[getSecureRandomInt(EFF_WORDLIST.length, rng)];
    if (capitalize) {
      word = word.charAt(0).toUpperCase() + word.slice(1);
    }
    chosenWords.push(word);
  }

  if (addNumber && chosenWords.length > 0) {
    const randNum = 10 + getSecureRandomInt(90, rng);
    const targetWordIdx = getSecureRandomInt(chosenWords.length, rng);
    chosenWords[targetWordIdx] = `${chosenWords[targetWordIdx]}${randNum}`;
  }

  return chosenWords.join(separator);
}

function computePasswordEntropy(password) {
  if (!password) return 0;
  let pool = 0;
  if (/[a-z]/.test(password)) pool += 26;
  if (/[A-Z]/.test(password)) pool += 26;
  if (/[0-9]/.test(password)) pool += 10;
  if (/[^a-zA-Z0-9]/.test(password)) pool += 32;
  if (pool <= 0) return 0;
  return password.length * (Math.log(pool) / Math.LN2);
}

function classifyPasswordStrength(password) {
  const bits = computePasswordEntropy(password);
  if (bits < 45) return { tier: 'weak', label: 'Weak', bits };
  if (bits < 65) return { tier: 'fair', label: 'Fair', bits };
  if (bits < 90) return { tier: 'strong', label: 'Strong', bits };
  return { tier: 'very-strong', label: 'Very Strong', bits };
}

function determineBridgeState(res) {
  if (!res || !res.success) return 'offline';
  if (res.paired === false) return 'unpaired';
  if (res.status === 'locked') return 'locked';
  if (res.status === 'unlocked') return 'unlocked';
  return 'unpaired';
}

function shouldRolloverTotpStep(lastStep, epochSeconds, period = 30) {
  const safePeriod = Number.isFinite(period) && period > 0 ? period : 30;
  const currentStep = Math.floor(epochSeconds / safePeriod);
  const rolled = lastStep !== null && currentStep !== lastStep;
  return { rolled, currentStep };
}

function formatOtpCode(code) {
  const clean = String(code || '').trim();
  if (clean.length === 6) return `${clean.slice(0, 3)} ${clean.slice(3)}`;
  if (clean.length === 8) return `${clean.slice(0, 4)} ${clean.slice(4)}`;
  return clean;
}

function hasVersionMismatch(bridgeVersion, extensionVersion) {
  if (!bridgeVersion || !extensionVersion) return false;
  const bParts = String(bridgeVersion).split('.');
  const eParts = String(extensionVersion).split('.');
  if (bParts.length < 2 || eParts.length < 2) return false;
  return bParts[0] !== eParts[0] || bParts[1] !== eParts[1];
}

function isHttpTabUrl(rawUrl) {
  if (!rawUrl || typeof rawUrl !== 'string') return false;
  try {
    const parsed = new URL(rawUrl);
    return parsed.protocol === 'http:' || parsed.protocol === 'https:';
  } catch (_) {
    return false;
  }
}

if (typeof document !== 'undefined') {
  document.addEventListener('DOMContentLoaded', async () => {
    // Elements - Header, Banner & Views
    const statusBadge = document.getElementById('statusBadge');
    const popupBanner = document.getElementById('popupBanner');
    const popupBannerText = document.getElementById('popupBannerText');
    const popupBannerClose = document.getElementById('popupBannerClose');
    const viewOffline = document.getElementById('viewOffline');
    const retryConnectionBtn = document.getElementById('retryConnectionBtn');
    const viewUnpaired = document.getElementById('viewUnpaired');
    const viewLocked = document.getElementById('viewLocked');
    const viewVault = document.getElementById('viewVault');
    const viewGenerator = document.getElementById('viewGenerator');
    const footerVersion = document.getElementById('footerVersion');

    // Elements - Tabs
    const tabBtnVault = document.getElementById('tabBtnVault');
    const tabBtnGenerator = document.getElementById('tabBtnGenerator');

    // Elements - Vault Tab
    const currentDomainEl = document.getElementById('currentDomain');
    const searchInput = document.getElementById('searchInput');
    const clearSearchBtn = document.getElementById('clearSearchBtn');
    const credentialsList = document.getElementById('credentialsList');
    const noMatchesState = document.getElementById('noMatchesState');
    const goToGeneratorBtn = document.getElementById('goToGeneratorBtn');
    const pairingCodeInput = document.getElementById('pairingCodeInput');
    const pairBtn = document.getElementById('pairBtn');
    const refreshLockBtn = document.getElementById('refreshLockBtn');

    // Elements - Generator Tab
    const generatedSecretText = document.getElementById('generatedSecretText');
    const regenSecretBtn = document.getElementById('regenSecretBtn');
    const copySecretBtn = document.getElementById('copySecretBtn');
    const saveSecretBtn = document.getElementById('saveSecretBtn');
    const fillSecretBtn = document.getElementById('fillSecretBtn');

    const entSeg1 = document.getElementById('entSeg1');
    const entSeg2 = document.getElementById('entSeg2');
    const entSeg3 = document.getElementById('entSeg3');
    const entSeg4 = document.getElementById('entSeg4');
    const entropyScoreLabel = document.getElementById('entropyScoreLabel');
    const entropyCrackLabel = document.getElementById('entropyCrackLabel');

    const modeBtnPassword = document.getElementById('modeBtnPassword');
    const modeBtnPassphrase = document.getElementById('modeBtnPassphrase');
    const passwordControls = document.getElementById('passwordControls');
    const passphraseControls = document.getElementById('passphraseControls');

    const lengthSlider = document.getElementById('lengthSlider');
    const lengthValueDisplay = document.getElementById('lengthValueDisplay');
    const chkUpper = document.getElementById('chkUpper');
    const chkLower = document.getElementById('chkLower');
    const chkNumbers = document.getElementById('chkNumbers');
    const chkSymbols = document.getElementById('chkSymbols');
    const chkAmbiguous = document.getElementById('chkAmbiguous');

    const wordCountSlider = document.getElementById('wordCountSlider');
    const wordCountValueDisplay = document.getElementById('wordCountValueDisplay');
    const separatorSelect = document.getElementById('separatorSelect');
    const chkCapitalize = document.getElementById('chkCapitalize');
    const chkAddNumber = document.getElementById('chkAddNumber');

    let currentTab = null;
    let allCredentials = [];
    let totpTickerInterval = null;
    const lastTotpStepByPeriod = new Map();
    let activeTabName = 'vault';
    let generatorMode = 'password';
    let bannerTimer = null;
    let autoPairAttempted = false;

    const extVersion =
      (typeof chrome !== 'undefined' &&
        chrome.runtime &&
        chrome.runtime.getManifest &&
        chrome.runtime.getManifest()?.version) ||
      '1.6.1';
    if (footerVersion) {
      footerVersion.innerText = `MultiPad v${extVersion}`;
    }

    function hideBanner() {
      if (bannerTimer) {
        clearTimeout(bannerTimer);
        bannerTimer = null;
      }
      if (popupBanner) {
        popupBanner.classList.add('hidden');
      }
    }

    function showBanner(message, type = 'error', autoHideMs = 4500) {
      if (!popupBanner || !popupBannerText) return;
      if (bannerTimer) {
        clearTimeout(bannerTimer);
        bannerTimer = null;
      }
      popupBannerText.innerText = message || '';
      popupBanner.className = `popup-banner banner-${type}`;
      if (autoHideMs > 0) {
        bannerTimer = setTimeout(hideBanner, autoHideMs);
      }
    }

    if (popupBannerClose) {
      popupBannerClose.addEventListener('click', hideBanner);
    }

    function sendRuntimeMessage(message) {
      return new Promise((resolve) => {
        if (
          typeof chrome === 'undefined' ||
          !chrome.runtime ||
          typeof chrome.runtime.sendMessage !== 'function'
        ) {
          resolve({ __runtimeError: 'Extension runtime unavailable' });
          return;
        }
        try {
          chrome.runtime.sendMessage(message, (res) => {
            const lastErr = chrome.runtime.lastError;
            if (lastErr) {
              resolve({ __runtimeError: lastErr.message || 'Runtime error' });
              return;
            }
            resolve(res);
          });
        } catch (err) {
          resolve({ __runtimeError: err && err.message ? err.message : 'Runtime error' });
        }
      });
    }

    function stopTotpTicker() {
      if (totpTickerInterval) {
        clearInterval(totpTickerInterval);
        totpTickerInterval = null;
      }
    }

    // -------------------------------------------------------------------------
    // Tab Switching
    // -------------------------------------------------------------------------
    function switchTab(tabName) {
      activeTabName = tabName;
      if (tabName === 'vault') {
        tabBtnVault.classList.add('active');
        tabBtnGenerator.classList.remove('active');
        viewGenerator.classList.add('hidden');
        checkState();
      } else {
        stopTotpTicker();
        tabBtnGenerator.classList.add('active');
        tabBtnVault.classList.remove('active');
        if (viewOffline) viewOffline.classList.add('hidden');
        viewUnpaired.classList.add('hidden');
        viewLocked.classList.add('hidden');
        viewVault.classList.add('hidden');
        viewGenerator.classList.remove('hidden');
        generateSecret();
      }
    }

    tabBtnVault.addEventListener('click', () => switchTab('vault'));
    tabBtnGenerator.addEventListener('click', () => switchTab('generator'));
    if (goToGeneratorBtn) {
      goToGeneratorBtn.addEventListener('click', () => switchTab('generator'));
    }

    // -------------------------------------------------------------------------
    // Active Tab Context Detection
    // -------------------------------------------------------------------------
    try {
      const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
      if (tabs && tabs.length > 0) {
        currentTab = tabs[0];
        const url = new URL(currentTab.url || 'about:blank');
        currentDomainEl.innerText = url.hostname || 'Active Tab';
        currentDomainEl.title = url.hostname || '';
      }
    } catch (_) {
      currentDomainEl.innerText = 'Browser Tab';
    }

    // -------------------------------------------------------------------------
    // Bridge State Management
    // -------------------------------------------------------------------------
    function setBridgeState(state) {
      if (state !== 'unlocked') {
        stopTotpTicker();
      }
      if (activeTabName !== 'vault') return;

      if (viewOffline) viewOffline.classList.add('hidden');
      viewUnpaired.classList.add('hidden');
      viewLocked.classList.add('hidden');
      viewVault.classList.add('hidden');

      statusBadge.className = 'status-badge';

      if (state === 'unlocked') {
        viewVault.classList.remove('hidden');
        statusBadge.innerText = 'Unlocked';
        statusBadge.classList.add('status-unlocked');
      } else if (state === 'locked') {
        viewLocked.classList.remove('hidden');
        statusBadge.innerText = 'Locked';
        statusBadge.classList.add('status-locked');
      } else if (state === 'offline') {
        if (viewOffline) {
          viewOffline.classList.remove('hidden');
        } else {
          viewUnpaired.classList.remove('hidden');
        }
        statusBadge.innerText = 'Offline';
        statusBadge.classList.add('status-offline');
      } else {
        viewUnpaired.classList.remove('hidden');
        statusBadge.innerText = 'Unpaired';
        statusBadge.classList.add('status-offline');
        if (pairingCodeInput && typeof pairingCodeInput.focus === 'function') {
          try {
            pairingCodeInput.focus();
          } catch (_) {}
        }
      }
    }

    async function checkState() {
      const res = await sendRuntimeMessage({ action: 'CHECK_STATUS' });
      if (!res || res.__runtimeError || !res.success) {
        setBridgeState('offline');
        return;
      }

      if (hasVersionMismatch(res.version, extVersion)) {
        showBanner(
          `Version mismatch: Desktop v${res.version} vs Extension v${extVersion}.`,
          'warning',
          6000
        );
      }

      const nextState = determineBridgeState(res);
      if (nextState === 'unpaired' && !autoPairAttempted) {
        autoPairAttempted = true;
        const autoRes = await sendRuntimeMessage({ action: 'TRY_AUTO_PAIR' });
        if (autoRes && !autoRes.__runtimeError && autoRes.success) {
          await checkState();
          return;
        }
        setBridgeState('unpaired');
        return;
      }

      setBridgeState(nextState);
      if (nextState === 'unlocked') {
        await loadCredentials();
      }
    }

    // -------------------------------------------------------------------------
    // Vault Tab Credential Loading & Rendering
    // -------------------------------------------------------------------------
    function applySearchFilterAndRender() {
      const q = searchInput ? searchInput.value.toLowerCase().trim() : '';
      if (clearSearchBtn) {
        if (q) {
          clearSearchBtn.classList.remove('hidden');
        } else {
          clearSearchBtn.classList.add('hidden');
        }
      }

      if (!q) {
        renderCredentials(allCredentials);
        return;
      }

      const filtered = allCredentials.filter((c) => {
        return (
          (c.title && c.title.toLowerCase().includes(q)) ||
          (c.username && c.username.toLowerCase().includes(q))
        );
      });
      renderCredentials(filtered);
    }

    async function loadCredentials() {
      if (!currentTab || !currentTab.url || !isHttpTabUrl(currentTab.url)) {
        allCredentials = [];
        renderCredentials([]);
        return;
      }

      const res = await sendRuntimeMessage({
        action: 'QUERY_CREDENTIALS',
        url: currentTab.url,
      });

      if (!res || res.__runtimeError || !res.success) {
        if (res && res.locked) {
          setBridgeState('locked');
          return;
        }
        if (res && (res.unauthorized || res.unpaired)) {
          setBridgeState('unpaired');
          showBanner(
            res.error || 'Session expired. Enter PIN to re-pair.',
            'warning'
          );
          return;
        }
        allCredentials = [];
        renderCredentials([]);
        return;
      }

      allCredentials = res.matches || [];
      applySearchFilterAndRender();
      startTotpTicker();
    }

    function renderCredentials(credentials) {
      credentialsList.innerHTML = '';

      if (credentials.length === 0) {
        noMatchesState.classList.remove('hidden');
        return;
      }

      noMatchesState.classList.add('hidden');

      for (const cred of credentials) {
        const card = document.createElement('div');
        card.className = 'credential-card';

        // Card Header
        const header = document.createElement('div');
        header.className = 'card-title-row';

        const title = document.createElement('div');
        title.className = 'card-title';
        title.innerText = cred.title || 'Login';
        title.title = cred.title || '';
        header.appendChild(title);

        if (cred.password) {
          const strength = classifyPasswordStrength(cred.password);
          const badge = document.createElement('span');
          badge.className = `strength-badge strength-${strength.tier}`;
          badge.innerText = strength.label;
          badge.title = `Estimated entropy: ${strength.bits.toFixed(0)} bits`;
          header.appendChild(badge);
        }
        card.appendChild(header);

        // Username Row
        const userRow = document.createElement('div');
        userRow.className = 'card-info-row';

        const userText = document.createElement('span');
        userText.className = 'card-username';
        userText.innerText = cred.username || '(No username)';
        userText.title = cred.username || '';
        userRow.appendChild(userText);

        const copyUserBtn = document.createElement('button');
        copyUserBtn.className = 'btn-text-action';
        copyUserBtn.innerText = '📋 Copy User';
        copyUserBtn.title = 'Copy username to clipboard';
        copyUserBtn.onclick = (e) => {
          e.stopPropagation();
          copyText(cred.username, copyUserBtn, '📋 Copy User');
        };
        userRow.appendChild(copyUserBtn);
        card.appendChild(userRow);

        // Password Row (with Reveal Toggle)
        const passRow = document.createElement('div');
        passRow.className = 'card-info-row';

        const passText = document.createElement('span');
        passText.className = 'card-password';
        passText.innerText = '••••••••••••';
        passRow.appendChild(passText);

        const passActions = document.createElement('div');
        passActions.style.display = 'flex';
        passActions.style.gap = '4px';

        let isRevealed = false;
        const revealBtn = document.createElement('button');
        revealBtn.className = 'btn-text-action';
        revealBtn.innerText = '👁️';
        revealBtn.title = 'Reveal / Hide password';
        revealBtn.onclick = (e) => {
          e.stopPropagation();
          isRevealed = !isRevealed;
          if (isRevealed) {
            passText.innerText = cred.password || '';
            revealBtn.innerText = '🙈';
          } else {
            passText.innerText = '••••••••••••';
            revealBtn.innerText = '👁️';
          }
        };
        passActions.appendChild(revealBtn);

        const copyPassBtn = document.createElement('button');
        copyPassBtn.className = 'btn-text-action';
        copyPassBtn.innerText = '🔑 Copy';
        copyPassBtn.title = 'Copy password to clipboard';
        copyPassBtn.onclick = (e) => {
          e.stopPropagation();
          copyText(cred.password, copyPassBtn, '🔑 Copy');
        };
        passActions.appendChild(copyPassBtn);
        passRow.appendChild(passActions);
        card.appendChild(passRow);

        // Live TOTP Ticker Row (if TOTP token exists)
        if (cred.totp) {
          const totpBox = document.createElement('div');
          totpBox.className = 'totp-ticker-box';
          totpBox.title = 'Click to copy 2FA code';

          const totpHeader = document.createElement('div');
          totpHeader.className = 'totp-header';
          totpHeader.innerHTML = '<span>2FA Authenticator</span><span class="totp-seconds-label">...</span>';
          totpBox.appendChild(totpHeader);

          const totpCodeRow = document.createElement('div');
          totpCodeRow.className = 'totp-code-row';

          const totpCode = document.createElement('span');
          totpCode.className = 'totp-code';
          totpCode.innerText = formatOtpCode(cred.totp);
          totpCodeRow.appendChild(totpCode);

          const copyTotpBadge = document.createElement('span');
          copyTotpBadge.className = 'totp-seconds-badge';
          copyTotpBadge.innerText = 'Copy';
          totpCodeRow.appendChild(copyTotpBadge);
          totpBox.appendChild(totpCodeRow);

          const progressBg = document.createElement('div');
          progressBg.className = 'totp-progress-bar-bg';
          const progressFill = document.createElement('div');
          progressFill.className = 'totp-progress-bar-fill';
          progressBg.appendChild(progressFill);
          totpBox.appendChild(progressBg);

          totpBox.onclick = () => {
            copyText(cred.totp, copyTotpBadge, 'Copy');
          };

          const rawPeriod = Number(cred.totpPeriod);
          const safePeriod = Number.isFinite(rawPeriod) && rawPeriod > 0 ? rawPeriod : 30;
          totpBox.dataset.totpBox = 'true';
          totpBox.dataset.totpPeriod = String(safePeriod);
          card.appendChild(totpBox);
        }

        // Card Bottom Action Bar (Autofill)
        const bottomActions = document.createElement('div');
        bottomActions.className = 'card-bottom-actions';

        const autofillBtn = document.createElement('button');
        autofillBtn.className = 'btn-autofill-action';
        autofillBtn.innerText = '⚡ Autofill';
        autofillBtn.onclick = () => autofill(cred);
        bottomActions.appendChild(autofillBtn);
        card.appendChild(bottomActions);

        credentialsList.appendChild(card);
      }
    }

    // -------------------------------------------------------------------------
    // Animated Live TOTP Countdown Ticker (RFC 6238 dynamic period)
    // -------------------------------------------------------------------------
    function updateTotpVisuals() {
      const epochSeconds = Math.floor(Date.now() / 1000);
      const totpBoxes = document.querySelectorAll('[data-totp-box="true"]');
      const activePeriods = new Set();

      totpBoxes.forEach((box) => {
        const rawPeriod = Number(box.dataset && box.dataset.totpPeriod);
        const period = Number.isFinite(rawPeriod) && rawPeriod > 0 ? rawPeriod : 30;
        activePeriods.add(period);
        const secondsRemaining = period - (epochSeconds % period);
        const percentage = (secondsRemaining / period) * 100;

        const label = box.querySelector('.totp-seconds-label');
        if (label) label.innerText = `${secondsRemaining}s`;

        const fill = box.querySelector('.totp-progress-bar-fill');
        if (fill) fill.style.width = `${percentage}%`;

        if (secondsRemaining <= 5) {
          box.classList.add('totp-expiring');
        } else {
          box.classList.remove('totp-expiring');
        }
      });

      if (activePeriods.size === 0) {
        activePeriods.add(30);
      }

      let anyRolled = false;
      for (const period of activePeriods) {
        const prevStep = lastTotpStepByPeriod.has(period)
          ? lastTotpStepByPeriod.get(period)
          : null;
        const rollover = shouldRolloverTotpStep(prevStep, epochSeconds, period);
        lastTotpStepByPeriod.set(period, rollover.currentStep);
        if (rollover.rolled) {
          anyRolled = true;
        }
      }
      if (anyRolled) {
        loadCredentials();
      }
    }

    function startTotpTicker() {
      if (totpTickerInterval) clearInterval(totpTickerInterval);
      updateTotpVisuals();
      totpTickerInterval = setInterval(updateTotpVisuals, 1000);
    }

    // -------------------------------------------------------------------------
    // Actions: Autofill, Copy Text
    // -------------------------------------------------------------------------
    async function autofill(credential) {
      if (!currentTab || !currentTab.id) return;
      try {
        const res = await chrome.tabs.sendMessage(currentTab.id, {
          action: 'AUTOFILL_CREDENTIAL',
          credential: credential,
        });
        if (res && res.success === false) {
          showBanner(res.error || 'No login fields found on this page.', 'warning');
          return;
        }
        window.close();
      } catch (err) {
        showBanner('Could not autofill this page. Try refreshing the tab.', 'error');
      }
    }

    async function copyText(text, element, defaultText) {
      if (!text) return;
      try {
        await navigator.clipboard.writeText(text);
        element.innerText = '✓ Copied!';
        element.style.color = '#10B981';
        setTimeout(() => {
          element.innerText = defaultText;
          element.style.color = '';
        }, 1500);
      } catch (err) {
        showBanner('Clipboard write blocked by browser.', 'warning');
      }
    }

    // -------------------------------------------------------------------------
    // Search Filter with Clear
    // -------------------------------------------------------------------------
    searchInput.addEventListener('input', () => {
      applySearchFilterAndRender();
    });

    clearSearchBtn.addEventListener('click', () => {
      searchInput.value = '';
      applySearchFilterAndRender();
      searchInput.focus();
    });

    // -------------------------------------------------------------------------
    // Pairing & Refresh Actions
    // -------------------------------------------------------------------------
    async function submitPairing() {
      const code = pairingCodeInput ? pairingCodeInput.value.trim() : '';
      if (!/^\d{6}$/.test(code)) {
        showBanner('Please enter the 6-digit pairing PIN from MultiPad desktop.', 'warning');
        if (pairingCodeInput && typeof pairingCodeInput.focus === 'function') {
          try {
            pairingCodeInput.focus();
          } catch (_) {}
        }
        return;
      }

      pairBtn.disabled = true;
      pairBtn.innerText = 'Pairing...';
      const res = await sendRuntimeMessage({ action: 'PAIR', code: code });
      pairBtn.disabled = false;
      pairBtn.innerText = 'Pair with MultiPad';
      if (res && !res.__runtimeError && res.success) {
        hideBanner();
        showBanner('Paired with MultiPad desktop.', 'success', 2500);
        await checkState();
      } else {
        showBanner(
          res && res.error
            ? res.error
            : 'Pairing failed. Make sure MultiPad desktop is open and PIN is correct.',
          'error'
        );
      }
    }

    pairBtn.addEventListener('click', submitPairing);
    if (pairingCodeInput) {
      pairingCodeInput.addEventListener('keydown', (e) => {
        if (e.key === 'Enter') {
          e.preventDefault();
          submitPairing();
        }
      });
    }

    refreshLockBtn.addEventListener('click', () => {
      checkState();
    });

    if (retryConnectionBtn) {
      retryConnectionBtn.addEventListener('click', () => {
        checkState();
      });
    }

    // -------------------------------------------------------------------------
    // Feature 11: Cryptographically Secure Password / Passphrase Generator
    // -------------------------------------------------------------------------

    function saveGeneratorPrefs() {
      if (typeof chrome === 'undefined' || !chrome.storage || !chrome.storage.local) {
        return;
      }
      try {
        chrome.storage.local.set({
          generatorPrefs: {
            generatorMode,
            length: parseInt(lengthSlider.value, 10),
            upper: chkUpper.checked,
            lower: chkLower.checked,
            numbers: chkNumbers.checked,
            symbols: chkSymbols.checked,
            ambiguous: chkAmbiguous.checked,
            wordCount: parseInt(wordCountSlider.value, 10),
            separator: separatorSelect.value,
            capitalize: chkCapitalize.checked,
            addNumber: chkAddNumber.checked,
          },
        });
      } catch (_) {}
    }

    async function loadGeneratorPrefs() {
      if (
        typeof chrome === 'undefined' ||
        !chrome.storage ||
        !chrome.storage.local ||
        !chrome.storage.local.get
      ) {
        return;
      }
      try {
        const data = await chrome.storage.local.get(['generatorPrefs']);
        const prefs = data && data.generatorPrefs;
        if (!prefs || typeof prefs !== 'object') return;
        if (prefs.generatorMode === 'passphrase' || prefs.generatorMode === 'password') {
          generatorMode = prefs.generatorMode;
          if (generatorMode === 'passphrase') {
            modeBtnPassphrase.classList.add('active');
            modeBtnPassword.classList.remove('active');
            passphraseControls.classList.remove('hidden');
            passwordControls.classList.add('hidden');
          }
        }
        if (typeof prefs.length === 'number') lengthSlider.value = String(prefs.length);
        if (typeof prefs.upper === 'boolean') chkUpper.checked = prefs.upper;
        if (typeof prefs.lower === 'boolean') chkLower.checked = prefs.lower;
        if (typeof prefs.numbers === 'boolean') chkNumbers.checked = prefs.numbers;
        if (typeof prefs.symbols === 'boolean') chkSymbols.checked = prefs.symbols;
        if (typeof prefs.ambiguous === 'boolean') chkAmbiguous.checked = prefs.ambiguous;
        if (typeof prefs.wordCount === 'number') wordCountSlider.value = String(prefs.wordCount);
        if (typeof prefs.separator === 'string') separatorSelect.value = prefs.separator;
        if (typeof prefs.capitalize === 'boolean') chkCapitalize.checked = prefs.capitalize;
        if (typeof prefs.addNumber === 'boolean') chkAddNumber.checked = prefs.addNumber;
      } catch (_) {}
    }

    function updateEntropyMeter(entropyBits) {
      entSeg1.className = 'segment';
      entSeg2.className = 'segment';
      entSeg3.className = 'segment';
      entSeg4.className = 'segment';

      if (entropyBits < 45) {
        entSeg1.classList.add('weak');
        entropyScoreLabel.innerText = `Weak • ${entropyBits.toFixed(1)} bits`;
        entropyCrackLabel.innerText = 'Crackable in minutes';
      } else if (entropyBits < 65) {
        entSeg1.classList.add('fair');
        entSeg2.classList.add('fair');
        entropyScoreLabel.innerText = `Fair • ${entropyBits.toFixed(1)} bits`;
        entropyCrackLabel.innerText = 'Few weeks to crack';
      } else if (entropyBits < 90) {
        entSeg1.classList.add('strong');
        entSeg2.classList.add('strong');
        entSeg3.classList.add('strong');
        entropyScoreLabel.innerText = `Strong • ${entropyBits.toFixed(1)} bits`;
        entropyCrackLabel.innerText = 'Centuries to crack';
      } else {
        entSeg1.classList.add('very-strong');
        entSeg2.classList.add('very-strong');
        entSeg3.classList.add('very-strong');
        entSeg4.classList.add('very-strong');
        entropyScoreLabel.innerText = `Very Strong • ${entropyBits.toFixed(1)} bits`;
        entropyCrackLabel.innerText = 'Billions of years to crack';
      }
    }

    function generateSecret() {
      if (generatorMode === 'password') {
        const length = parseInt(lengthSlider.value, 10);
        lengthValueDisplay.innerText = length.toString();

        let pool = '';
        const requiredSets = [];

        const upper = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
        const lower = 'abcdefghijklmnopqrstuvwxyz';
        const numbers = '0123456789';
        const symbols = '!@#$%^&*()_+-=[]{}|;:,.<>?';

        if (chkUpper.checked) {
          pool += upper;
          requiredSets.push(upper);
        }
        if (chkLower.checked) {
          pool += lower;
          requiredSets.push(lower);
        }
        if (chkNumbers.checked) {
          pool += numbers;
          requiredSets.push(numbers);
        }
        if (chkSymbols.checked) {
          pool += symbols;
          requiredSets.push(symbols);
        }

        if (chkAmbiguous.checked) {
          const ambiguous = /[0Ol1I]/g;
          pool = pool.replace(ambiguous, '');
          for (let i = 0; i < requiredSets.length; i++) {
            requiredSets[i] = requiredSets[i].replace(ambiguous, '');
          }
        }

        if (pool.length === 0) {
          generatedSecretText.innerText = '(Select character set)';
          updateEntropyMeter(0);
          return;
        }

        const password = generatePasswordString(length, pool, requiredSets);
        generatedSecretText.innerText = password;

        const entropy = length * (Math.log(pool.length) / Math.LN2);
        updateEntropyMeter(entropy);
      } else {
        const wordCount = parseInt(wordCountSlider.value, 10);
        wordCountValueDisplay.innerText = wordCount.toString();
        const separator = separatorSelect.value;
        const capitalize = chkCapitalize.checked;
        const addNumber = chkAddNumber.checked;

        const passphrase = generatePassphraseString(
          wordCount,
          separator,
          capitalize,
          addNumber
        );
        generatedSecretText.innerText = passphrase;

        let entropy = wordCount * (Math.log(EFF_WORDLIST.length) / Math.LN2);
        if (addNumber) entropy += Math.log2(90);
        updateEntropyMeter(entropy);
      }
    }

    // Mode Selection Listeners
    modeBtnPassword.addEventListener('click', () => {
      generatorMode = 'password';
      modeBtnPassword.classList.add('active');
      modeBtnPassphrase.classList.remove('active');
      passwordControls.classList.remove('hidden');
      passphraseControls.classList.add('hidden');
      saveGeneratorPrefs();
      generateSecret();
    });

    modeBtnPassphrase.addEventListener('click', () => {
      generatorMode = 'passphrase';
      modeBtnPassphrase.classList.add('active');
      modeBtnPassword.classList.remove('active');
      passphraseControls.classList.remove('hidden');
      passwordControls.classList.add('hidden');
      saveGeneratorPrefs();
      generateSecret();
    });

    // Generator Input Listeners
    const onGenSettingChanged = () => {
      saveGeneratorPrefs();
      generateSecret();
    };
    lengthSlider.addEventListener('input', onGenSettingChanged);
    chkUpper.addEventListener('change', onGenSettingChanged);
    chkLower.addEventListener('change', onGenSettingChanged);
    chkNumbers.addEventListener('change', onGenSettingChanged);
    chkSymbols.addEventListener('change', onGenSettingChanged);
    chkAmbiguous.addEventListener('change', onGenSettingChanged);

    wordCountSlider.addEventListener('input', onGenSettingChanged);
    separatorSelect.addEventListener('change', onGenSettingChanged);
    chkCapitalize.addEventListener('change', onGenSettingChanged);
    chkAddNumber.addEventListener('change', onGenSettingChanged);

    regenSecretBtn.addEventListener('click', generateSecret);
    generatedSecretText.addEventListener('click', () => {
      copyText(generatedSecretText.innerText, copySecretBtn, '📋');
    });

    copySecretBtn.addEventListener('click', () => {
      copyText(generatedSecretText.innerText, copySecretBtn, '📋');
    });

    if (saveSecretBtn) {
      saveSecretBtn.addEventListener('click', async () => {
        const secret = generatedSecretText.innerText;
        if (!secret || secret === '(Select character set)') return;
        const rawUrl = (currentTab && currentTab.url) ? currentTab.url : '';
        const targetUrl = isHttpTabUrl(rawUrl) ? rawUrl : '';
        const res = await sendRuntimeMessage({
          action: 'CAPTURE_CREDENTIAL',
          url: targetUrl,
          username: '',
          password: secret,
        });
        if (res && !res.__runtimeError && res.success) {
          showBanner('Generated secret saved to MultiPad vault.', 'success', 3000);
        } else if (res && res.locked) {
          showBanner('Unlock MultiPad desktop vault before saving.', 'warning');
        } else if (res && (res.unauthorized || res.unpaired)) {
          showBanner('Pair extension with MultiPad desktop before saving.', 'warning');
        } else {
          showBanner((res && res.error) || 'Failed to save generated secret.', 'error');
        }
      });
    }

    fillSecretBtn.addEventListener('click', async () => {
      const secret = generatedSecretText.innerText;
      if (!secret || !currentTab || !currentTab.id) return;

      try {
        const res = await chrome.tabs.sendMessage(currentTab.id, {
          action: 'FILL_GENERATED_PASSWORD',
          password: secret,
        });
        if (res && res.success === false) {
          showBanner(
            res.error || 'No suitable input field found to fill password.',
            'warning'
          );
          return;
        }
        window.close();
      } catch (err) {
        showBanner('Could not fill generated password on this page.', 'error');
      }
    });

    // Initial Startup
    await loadGeneratorPrefs();
    await checkState();
    generateSecret();
  });
}

if (typeof module !== 'undefined' && module.exports) {
  module.exports = {
    EFF_WORDLIST,
    getSecureRandomInt,
    generatePasswordString,
    generatePassphraseString,
    computePasswordEntropy,
    classifyPasswordStrength,
    determineBridgeState,
    shouldRolloverTotpStep,
    hasVersionMismatch,
    isHttpTabUrl,
  };
}
