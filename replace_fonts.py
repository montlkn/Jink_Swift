import os
import re
import sys

def process_file(filepath):
    with open(filepath, 'r') as f:
        content = f.read()

    # We will find all occurrences of .font(.system(...))
    # To handle Images, we can check a few characters before .font
    
    def replacer(match):
        full_match = match.group(0)
        prefix = match.group(1)
        inner = match.group(2)
        
        size_match = re.search(r'size:\s*([^,}]+)', inner)
        weight_match = re.search(r'weight:\s*\.([a-zA-Z]+)', inner)
        design_match = re.search(r'design:\s*\.([a-zA-Z]+)', inner)
        
        if not size_match:
            return full_match # fallback
        
        size = size_match.group(1).strip()
        weight = weight_match.group(1) if weight_match else None
        design = design_match.group(1) if design_match else None

        # Determine if it's preceded by Image
        is_image = 'Image' in prefix
        
        # If it's an image and has only size, we can leave it as is
        if is_image and not weight and not design:
            return full_match

        is_title_bold = False
        try:
            size_num = float(size)
            if size_num >= 18:
                is_title_bold = True
        except ValueError:
            is_title_bold = True # e.g. hasImages ? 16 : 20

        use_archivo = False
        if design == 'serif':
            use_archivo = True
        elif weight in ['black', 'heavy']:
            use_archivo = True
        elif weight == 'bold' and is_title_bold:
            use_archivo = True
        
        # Special case for numbers/large text without specific weights?
        # The rule says: "For anything with design: .serif or weight: .black or .heavy or .bold (when used for titles/headers/numbers), map to .font(.archivoBlack(size: X))"
        # If weight is None but design is serif, we already catch it.
        # If it's just very large size (e.g. 48, 64) it's likely a number/header. Let's make size >= 48 default to archivoBlack? No, the rule says "with weight: .black or .heavy or .bold". If it has no weight, we shouldn't assume. But let's check weight.
        
        if use_archivo:
            new_font = f'.font(.archivoBlack(size: {size}))'
        else:
            w = weight if weight else 'regular'
            new_font = f'.font(.workSans(size: {size}, weight: .{w}))'
            
        return prefix + new_font

    # We capture up to 20 chars before .font to see if it's Image related
    pattern = re.compile(r'(.{0,20})\.font\(\.system\((.*?)\)\)', re.DOTALL)
    
    new_content = pattern.sub(replacer, content)
    
    if new_content != content:
        with open(filepath, 'w') as f:
            f.write(new_content)
        print(f"Updated {filepath}")

for root, _, files in os.walk('jink/JinkApp'):
    for file in files:
        if file.endswith('.swift') and file != 'AppFonts.swift':
            process_file(os.path.join(root, file))
